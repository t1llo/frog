import AVFoundation
import CoreAudio
import Foundation
import FrogCore

/// Opens the microphone and delivers 16 kHz mono Float32 samples. `CaptureMicrophone` is the real one; tests pass a fake.
protocol AudioCaptureEngine: AnyObject, Sendable {
    /// `deviceUID` is a `Microphone.uid`; nil opens the macOS default input. `receive` runs on a capture queue.
    func start(deviceUID: String?, receive: @escaping @Sendable ([Float]) -> Void) async throws
    /// Stops and waits until the last buffers were delivered.
    func stop() async
}

/// Input-only capture with AVCaptureSession, not AVAudioEngine: an engine with an output node makes macOS reset the
/// speaker's mute state and reconfigure Bluetooth headsets (the old app's hard-won fix), while a capture session lets
/// macOS handle format changes on its own. Session work and sample delivery stay on one serial queue, which also
/// orders the teardown of one recording before the next one starts.
final class CaptureMicrophone: AudioCaptureEngine, @unchecked Sendable {
    private static let queue = DispatchQueue(label: "xyz.beffa.frog.microphone", qos: .userInitiated)
    private let lock = NSLock()
    private var capture: Capture?

    func start(deviceUID: String?, receive: @escaping @Sendable ([Float]) -> Void) async throws {
        try Task.checkCancellation()
        // Run AVCaptureDevice lookup and AVCaptureSession setup on the dedicated microphone queue so @MainActor
        // never stalls when opening the mic, and teardown of any previous capture stays serialized before start.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            Self.queue.async {
                do {
                    let device = deviceUID.flatMap { AVCaptureDevice(uniqueID: $0) }
                        ?? (deviceUID == nil ? AVCaptureDevice.default(for: .audio) : nil)
                    guard let device else {
                        throw IntelligenceError("The chosen microphone isn't connected. Choose another microphone in Dictation.")
                    }
                    let capture = try Capture(device: device, queue: Self.queue, receive: receive)
                    let previous = self.lock.withLock { () -> Capture? in
                        defer { self.capture = capture }
                        return self.capture
                    }
                    continuation.resume()
                    previous?.stop()
                    capture.start()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        guard let capture = lock.withLock({ () -> Capture? in
            defer { self.capture = nil }
            return self.capture
        }) else { return }
        await withCheckedContinuation { continuation in
            Self.queue.async {
                capture.stop()
                continuation.resume()
            }
        }
    }

    static func connected() -> [Microphone] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Microphone(uid: $0.uniqueID, name: $0.localizedName) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private final class Capture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
        private let session = AVCaptureSession()
        private let output = AVCaptureAudioDataOutput()
        private let receive: @Sendable ([Float]) -> Void

        init(device: AVCaptureDevice, queue: DispatchQueue, receive: @escaping @Sendable ([Float]) -> Void) throws {
            self.receive = receive
            super.init()
            let input: AVCaptureDeviceInput
            do {
                input = try AVCaptureDeviceInput(device: device)
            } catch {
                throw IntelligenceError("Frog can't open \(device.localizedName). Allow Frog in System Settings → Privacy & Security → Microphone.")
            }
            guard session.canAddInput(input), session.canAddOutput(output) else {
                throw IntelligenceError("\(device.localizedName) can't record audio. Choose another microphone.")
            }
            output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                                    AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                                    AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                                    AVLinearPCMIsNonInterleaved: false]
            output.setSampleBufferDelegate(self, queue: queue)
            session.beginConfiguration()
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
        }

        func start() { session.startRunning() }

        func stop() {
            output.setSampleBufferDelegate(nil, queue: nil)
            session.stopRunning()
        }

        func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
            guard session.isRunning,
                  let description = CMSampleBufferGetFormatDescription(buffer),
                  let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate == 16_000,
                  format.mChannelsPerFrame == 1, format.mBitsPerChannel == 32,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  let block = CMSampleBufferGetDataBuffer(buffer) else { return }
            let count = CMSampleBufferGetNumSamples(buffer)
            guard count > 0, CMBlockBufferGetDataLength(block) == count * MemoryLayout<Float>.size else { return }
            var samples = [Float](repeating: 0, count: count)
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            if status == kCMBlockBufferNoErr { receive(samples) }
        }
    }
}

/// Core Audio's device list changes when a microphone or headset is connected or removed.
enum AudioDeviceChanges {
    private static let changed = Notification.Name("FrogAudioDeviceListChanged")
    /// One listener for the life of the app: Swift passes a new block for each call, so a block listener could not be
    /// matched for removal.
    private static let listening: Bool = {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        return AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.global(qos: .utility)) { _, _ in
            NotificationCenter.default.post(name: changed, object: nil)
        } == noErr
    }()

    /// Yields after each change of the list until the iteration ends. A burst of changes waits as one.
    static func stream() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard listening else { continuation.finish(); return }
            let observer = NotificationCenter.default.addObserver(forName: changed, object: nil, queue: nil) { _ in continuation.yield() }
            nonisolated(unsafe) let token = observer
            continuation.onTermination = { _ in NotificationCenter.default.removeObserver(token) }
        }
    }
}

/// What a recording asks of the Mac's sound output. Tests stand in for the real device.
protocol OutputMuting: AnyObject, Sendable {
    func mute() throws
    func restore()
}

/// Mutes the default output while recording and restores only the device this recording muted, and only when it was
/// not muted already.
final class OutputMute: OutputMuting, @unchecked Sendable {
    private let lock = NSLock()
    private var device: AudioObjectID?

    func mute() throws {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var output = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &output) == noErr else {
            throw IntelligenceError("Frog can't find the Mac's sound output to mute it.")
        }
        address = Self.muteAddress
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(output, &address, 0, nil, &size, &muted) == noErr else {
            throw IntelligenceError("This sound output can't be muted. Turn off muting while recording, or choose another output.")
        }
        guard muted == 0 else { return }
        muted = 1
        guard AudioObjectSetPropertyData(output, &address, 0, nil, size, &muted) == noErr else {
            throw IntelligenceError("The sound output could not be muted.")
        }
        lock.withLock { device = output }
    }

    func restore() {
        guard let device = lock.withLock({ () -> AudioObjectID? in
            defer { self.device = nil }
            return self.device
        }) else { return }
        var address = Self.muteAddress
        var muted: UInt32 = 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &muted)
    }

    deinit { restore() }

    private static var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}

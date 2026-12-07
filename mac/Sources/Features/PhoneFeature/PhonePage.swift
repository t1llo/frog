import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import FrogCore
import FrogKit
import SwiftUI

/// The Phone page: pairing, the paired phones, sending, and what went back and forth.
struct PhonePage: View {
    let phone: PhoneController
    let settings: SettingsBox<PhoneSettings>
    let setAutoSend: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var appear: AnyTransition { reduceMotion ? .opacity : .offset(y: 6).combined(with: .opacity) }

    var body: some View {
        FrogPage {
            FrogPageHeader("Phone", subtitle: "Clipboard and files, shared with Frog Companion on Android") {
                if phone.pairing == nil, !phone.phones.isEmpty {
                    FrogAddButton("Pair a phone", action: pair)
                }
            }
            if let pairing = phone.pairing {
                PhonePairingSection(pairing: pairing) { withAnimation(FrogMotion.exit) { phone.endPairing() } }
                    .transition(appear)
            }
            phonesSection
            if !phone.phones.isEmpty {
                PhoneSendSection(phone: phone, autoSend: Binding(
                    get: { settings.value.autoSend },
                    set: { setAutoSend($0) }
                ))
            }
            if !phone.recents.isEmpty {
                PhoneRecentsSection(phone: phone).transition(appear)
            }
        }
        .animation(reduceMotion ? nil : FrogMotion.reveal, value: phone.pairing)
        .animation(reduceMotion ? nil : FrogMotion.reveal, value: phone.recents.isEmpty)
    }

    private func pair() { withAnimation(FrogMotion.reveal) { phone.beginPairing() } }

    @ViewBuilder private var phonesSection: some View {
        let alone = phone.phones.isEmpty && phone.pairing == nil && phone.recents.isEmpty
        FrogSection(alone ? nil : "Paired devices", count: phone.phones.isEmpty ? nil : phone.phones.count) {
            if phone.phones.isEmpty {
                FrogEmptyState(symbol: PhoneFeature.info.symbol, title: "No phone paired",
                               message: "Install Frog Companion on your Android phone, then pair it.", tint: .green) {
                    if phone.pairing == nil {
                        Button("Pair a phone", action: pair).buttonStyle(.frog(.primary))
                    }
                }
            } else {
                ForEach(phone.phones) { paired in
                    PhoneRow(paired: paired, connection: phone.connection(for: paired)) { phone.unpair(paired) }
                }
                if phone.overall == .offline {
                    FrogRowNote("Open Frog Companion on the same Wi-Fi or nearby Bluetooth to reconnect.")
                }
                if let issue = Self.bluetoothIssue(phone.bluetooth) {
                    FrogRowNote(issue, tone: FrogStyle.warning)
                }
            }
        }
    }

    private static func bluetoothIssue(_ availability: PhoneBluetoothAvailability) -> String? {
        switch availability {
        case .off: "Bluetooth is off: your phone needs the same Wi-Fi."
        case .unauthorized: "Bluetooth is not allowed: Privacy & Security → Bluetooth."
        case .unsupported: "No Bluetooth link on this Mac: your phone needs the same Wi-Fi."
        case .on, .unknown: nil
        }
    }
}

private struct PhonePairingSection: View {
    let pairing: PhoneController.Pairing
    let close: () -> Void

    var body: some View {
        FrogSection("Pair a phone") {
            if let name = pairing.pairedPhoneName {
                FrogRow("\(name) is paired", icon: {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(FrogStyle.good)
                        .accessibilityHidden(true)
                }) {
                    Button("Done", action: close).buttonStyle(.frog(.primary))
                }
            } else {
                HStack(alignment: .center, spacing: 20) {
                    PhoneQRCode(text: pairing.url)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Scan with Frog Companion").font(FrogType.section).foregroundStyle(FrogStyle.ink)
                        Text("The code works for 10 minutes.").font(FrogType.body).foregroundStyle(FrogStyle.muted)
                        FrogLoadingNote("Waiting for your phone…")
                        Button("Cancel", action: close).buttonStyle(.frog()).padding(.top, 6)
                    }
                    Spacer(minLength: 0)
                }.padding(.vertical, 12)
            }
        }
    }
}

/// A crisp black-on-white QR code, drawn without smoothing.
private struct PhoneQRCode: View {
    let text: String

    var body: some View {
        Group {
            if let image = Self.image(for: text) {
                Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Image(systemName: "qrcode").font(.system(size: 40)).foregroundStyle(FrogStyle.muted)
            }
        }
        .frame(width: 160, height: 160).padding(10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: FrogStyle.controlRadius))
        .accessibilityLabel("Pairing code")
    }

    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}

private struct PhoneRow: View {
    let paired: PairedPhone
    let connection: PhoneController.Connection
    let unpair: () -> Void

    var body: some View {
        FrogRow(paired.name, icon: { FrogIconTile(symbol: "iphone", tint: .green, size: .list) }) {
            HStack(spacing: FrogStyle.space8) {
                FrogStatusLabel(connection.label, tone: connection == .offline ? .off : .good)
                Button("Unpair", action: unpair).buttonStyle(.frog(.destructive))
            }
        }
    }
}

private struct PhoneSendSection: View {
    let phone: PhoneController
    @Binding var autoSend: Bool
    @State private var notice: String?

    var body: some View {
        let paired = !phone.phones.isEmpty
        let offline = paired && phone.overall == .offline
        FrogSection("Send", footer: offline ? "Sending is available once your phone reconnects." : nil) {
            FrogRow("Send copies automatically", caption: paired ? "Text and images, never passwords or keys" : "Pair a phone first.") {
                Toggle("Send copies automatically", isOn: $autoSend)
                    .labelsHidden().toggleStyle(.frogSwitch).disabled(!paired)
            }
            if paired {
                FrogRow("Clipboard", caption: "Also files copied in Finder") {
                    Button("Send") {
                        Task { notice = await phone.sendClipboard() }
                    }
                    .buttonStyle(.frog())
                    .frogDisabled(offline ? "Connect your phone to send" : nil)
                }
                FrogRow("Files", caption: "Up to 200 MB each") {
                    Button("Choose…", action: chooseFiles)
                        .buttonStyle(.frog())
                        .frogDisabled(offline ? "Connect your phone to send" : nil)
                }
            }
            if let notice { FrogRowNote(notice) }
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Send"
        guard panel.runModal() == .OK else { return }
        notice = phone.sendFiles(panel.urls)
    }
}

private struct PhoneRecentsSection: View {
    let phone: PhoneController

    var body: some View {
        FrogSection("Recent", accessory: {
            Button("Clear") { withAnimation(FrogMotion.exit) { phone.clearRecents() } }.buttonStyle(.frog())
        }) {
            ForEach(phone.recents) { item in PhoneRecentRow(item: item) }
        }
    }
}

private struct PhoneRecentRow: View {
    let item: PhoneRecentItem

    private var symbol: String {
        switch item.kind {
        case .text: "text.alignleft"
        case .image: "photo"
        case .file: "doc"
        }
    }

    private var status: String {
        switch item.status {
        case .sending: "Sending to \(item.peerName)"
        case .delivered: "Sent to \(item.peerName)"
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .notDelivered: "Not sent: no phone connected"
        case .received: "From \(item.peerName)"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.direction == .sent ? "arrow.up.right" : "arrow.down.left")
                .font(FrogType.label).foregroundStyle(item.direction == .sent ? FrogStyle.muted : FrogStyle.accentText)
                .frame(width: 16).accessibilityLabel(item.direction == .sent ? "Sent" : "Received")
            Image(systemName: symbol).font(FrogType.label).foregroundStyle(FrogStyle.muted).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(FrogType.body).foregroundStyle(FrogStyle.ink).lineLimit(1).truncationMode(.middle)
                Text("\(status) · \(item.date.formatted(date: .omitted, time: .shortened))")
                    .font(FrogType.small).foregroundStyle(item.status == .notDelivered ? FrogStyle.warning : FrogStyle.muted)
            }
            Spacer(minLength: 8)
            if let url = item.fileURL, item.direction == .received {
                IconAction("Show in Finder", symbol: "arrow.up.forward") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }.padding(.vertical, 6).frame(minHeight: FrogStyle.rowHeight)
    }
}

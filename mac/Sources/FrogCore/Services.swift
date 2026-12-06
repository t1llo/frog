/// The system services the app built at launch, looked up by the protocol a feature asks for.
///
/// Register each service under its protocol (`services.register(InputService.self, LiveInputService())`), so a test can
/// register a fake under the same protocol.
@MainActor
public final class Services {
    private var entries: [ObjectIdentifier: Any] = [:]

    public init() {}

    public func register<T>(_ type: T.Type, _ instance: T) {
        entries[ObjectIdentifier(type)] = instance
    }

    public func resolve<T>(_ type: T.Type) -> T {
        guard let instance = entries[ObjectIdentifier(type)] as? T else {
            preconditionFailure("No service registered for \(type). Register it in the composition root.")
        }
        return instance
    }

    public func resolveIfPresent<T>(_ type: T.Type) -> T? {
        entries[ObjectIdentifier(type)] as? T
    }
}

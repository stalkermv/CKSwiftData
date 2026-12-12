import Foundation

/// Explicit relationship loading state. An unloaded relationship is not
/// represented by an empty collection or a nil value.
public enum CloudRelationshipState<Value> {
    case unloaded
    case loaded(Value)
    case failed(CloudModelError)

    public var value: Value? {
        guard case let .loaded(value) = self else { return nil }
        return value
    }

    public var error: CloudModelError? {
        guard case let .failed(error) = self else { return nil }
        return error
    }
}

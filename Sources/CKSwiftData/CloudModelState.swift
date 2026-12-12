import Foundation

/// The lifecycle of a record tracked by a local context.
public enum CloudModelState: String, Codable, Hashable, Sendable {
    case detached
    case inserted
    case clean
    case dirty
    case deleted
}

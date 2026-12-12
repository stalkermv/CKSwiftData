import Foundation

public extension CloudStoreConfiguration {
    /// Returns the record zone represented by this store location. Public
    /// databases use a stable synthetic zone because CloudKit public records
    /// are not owned by a private custom zone.
    func recordZoneIdentifier() throws -> CloudZoneIdentifier {
        switch location {
        case .publicDatabase:
            try CloudZoneIdentifier("public")
        case let .privateDatabase(zone):
            switch zone {
            case .default:
                try CloudZoneIdentifier("_defaultZone")
            case let .custom(identifier):
                identifier
            }
        case let .sharedDatabase(zone):
            switch zone {
            case let .custom(identifier):
                identifier
            }
        }
    }
}

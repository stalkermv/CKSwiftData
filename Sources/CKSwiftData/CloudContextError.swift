import Foundation

/// Errors raised before a record operation reaches the database client.
public enum CloudContextError: Error, Codable, Equatable, Hashable, Sendable {
    case unknownModel(CloudModelIdentifier)
    case invalidZone(expected: CloudZoneIdentifier, actual: CloudZoneIdentifier)
    case recordBelongsToAnotherModel(
        CloudRecordIdentifier,
        expected: CloudModelIdentifier,
        actual: CloudModelIdentifier
    )
    case recordAlreadyTracked(CloudRecordIdentifier)
    case cannotModifyDeletedRecord(CloudRecordIdentifier)
    case cannotDiscardUntrackedRecord(CloudRecordIdentifier)
    case missingConflictServerSnapshot(CloudRecordIdentifier)
    case partialSnapshotRequiresFullFetch(CloudRecordIdentifier)
    case partialRefreshRequiresFullFetch(CloudModelIdentifier)
}

import Foundation

/// A page of materialized models and an explicit continuation cursor.
public struct CloudModelPage<Model: CloudPersistentModel> {
    public let models: [Model]
    public let nextCursor: CloudPageCursor?
    public let failures: [CloudRecordFailure]

    public init(
        models: [Model],
        nextCursor: CloudPageCursor?,
        failures: [CloudRecordFailure] = []
    ) {
        self.models = models
        self.nextCursor = nextCursor
        self.failures = failures
    }
}

import Foundation

/// A typed fetch request for one model declaration.
public struct CloudFetchDescriptor<Model: CloudPersistentModel>: Sendable {
    public let request: CloudRecordFetchRequest

    public init(
        limit: Int = 100,
        cursor: CloudPageCursor? = nil,
        desiredFields: Set<CloudFieldIdentifier> = []
    ) throws {
        let modelID = try Model.cloudModelIdentifier()
        request = try CloudRecordFetchRequest(
            modelID: modelID,
            limit: limit,
            cursor: cursor,
            desiredFields: desiredFields
        )
    }
}

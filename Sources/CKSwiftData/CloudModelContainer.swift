import Foundation

/// A complete container assembled from an immutable schema and injected
/// database client. No CloudKit singleton is created implicitly.
@MainActor
public final class CloudModelContainer {
    public let schema: CloudSchema
    public let configuration: CloudStoreConfiguration
    public let store: CloudKitRecordStore
    public let recordContext: CloudRecordContext
    public let mainContext: CloudModelContext

    public init(
        schema: CloudSchema,
        configuration: CloudStoreConfiguration,
        client: any CloudDatabaseClient
    ) throws {
        self.schema = schema
        self.configuration = configuration
        store = CloudKitRecordStore(
            schema: schema,
            configuration: configuration,
            client: client
        )
        recordContext = CloudRecordContext(store: store)
        mainContext = try CloudModelContext(
            recordContext: recordContext,
            zone: configuration.recordZoneIdentifier()
        )
    }
}

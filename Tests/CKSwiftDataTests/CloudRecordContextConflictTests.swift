import CKSwiftData
import Testing

@Suite("CloudRecordContext conflicts and rejected writes")
@MainActor
struct CloudRecordContextConflictTests {
    @Test
    func fullFetchKeepsOptimisticConflictForDirtyFullBaseline() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-full-conflict", zone: zone)
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let initial = try CloudRecordSnapshot(
            id: id,
            modelID: modelID,
            changeTag: "c1",
            fields: [title: .string("server")]
        )
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [initial])
        let context = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )

        _ = try await context.fetch(CloudRecordFetchRequest(modelID: modelID))
        try context.stage(
            CloudRecordMutation(
                id: id,
                modelID: modelID,
                values: [title: .string("local")],
                policy: .update(expectedChangeTag: "c1")
            )
        )
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: id,
                modelID: modelID,
                values: [title: .string("remote")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        _ = try await context.fetch(CloudRecordFetchRequest(modelID: modelID))
        do {
            _ = try await context.save()
            Issue.record("A full fetch must not rebase an existing full-baseline mutation")
        } catch let error as CloudModelError {
            #expect(error == .conflict(
                id,
                expectedChangeTag: "c1",
                actualChangeTag: "c2"
            ))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(context.state(for: id) == .dirty)
    }

    @Test
    func discardRefreshReattachesRemoteAfterInsertedIDCollision() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-collision", zone: zone)
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let remote = try CloudRecordSnapshot(
            id: id,
            modelID: modelID,
            changeTag: "c1",
            fields: [title: .string("remote")]
        )
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [remote])
        let context = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )
        try context.insert(
            CloudRecordSnapshot(
                id: id,
                modelID: modelID,
                fields: [title: .string("local insert")]
            )
        )

        let page = try await context.refresh(
            CloudRecordFetchRequest(modelID: modelID),
            discardLocalChanges: true
        )
        #expect(page.snapshots.first?.fields[title] == .string("remote"))
        #expect(context.state(for: id) == .clean)
        #expect(context.snapshot(for: id)?.fields[title] == .string("remote"))
    }

    @Test
    func conflictExposesServerAndSupportsExplicitClientResolution() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-1", zone: zone)
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: id,
                modelID: modelID,
                changeTag: "c1",
                fields: [title: .string("server")]
            )
        ])
        let context = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )
        _ = try await context.fetch(CloudRecordFetchRequest(modelID: modelID))
        try context.stage(
            CloudRecordMutation(
                id: id,
                modelID: modelID,
                values: [title: .string("client")],
                policy: .update(expectedChangeTag: "stale")
            )
        )
        let result = try await context.save(atomic: false)
        #expect(result.failures.count == 1)
        #expect(context.conflict(for: id)?.server?.fields[title] == .string("server"))

        try context.resolveConflict(for: id, using: .useClient)
        let retry = try await context.save()
        #expect(retry.saved.first?.fields[title] == .string("client"))
        #expect(context.conflict(for: id) == nil)
        #expect(context.state(for: id) == .clean)
    }

    @Test
    func storeRejectsMutationsOutsideConfiguredZone() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let context = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )
        let foreignID = try CloudRecordIdentifier(
            recordName: "task-foreign",
            zone: CloudZoneIdentifier("other")
        )
        do {
            _ = try await context.store.modify(
                saving: [CloudRecordMutation(
                    id: foreignID,
                    modelID: modelID,
                    values: [title: .string("blocked")]
                )],
                deleting: []
            )
            Issue.record("a mutation outside the configured zone must be rejected")
        } catch let error as CloudContextError {
            #expect(try error == .invalidZone(
                expected: CloudZoneIdentifier("private"),
                actual: CloudZoneIdentifier("other")
            ))
        }
    }
}

import CKSwiftData
import Testing

@Suite("CloudRecordContext fetch, save and rollback")
@MainActor
struct CloudRecordContextTests {
    @Test
    func fetchTracksCleanValuesAndSavePromotesStagedValues() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-1", zone: zone)
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let initial = try CloudRecordSnapshot(
            id: id,
            modelID: modelID,
            changeTag: "c1",
            fields: [title: .string("old")]
        )
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [initial])
        let configuration = try CloudStoreConfiguration.privateTestZone()
        let context = CloudRecordContext(
            schema: schema,
            configuration: configuration,
            client: client
        )

        _ = try await context.fetch(CloudRecordFetchRequest(modelID: modelID))
        #expect(context.state(for: id) == .clean)
        #expect(context.snapshot(for: id)?.fields[title] == .string("old"))

        let mutation = try CloudRecordMutation(
            id: id,
            modelID: modelID,
            values: [title: .string("new")],
            policy: .update(expectedChangeTag: "c1")
        )
        try context.stage(mutation)
        #expect(context.state(for: id) == .dirty)
        #expect(context.hasChanges)

        let result = try await context.save()
        #expect(result.failures.isEmpty)
        #expect(context.state(for: id) == .clean)
        #expect(context.snapshot(for: id)?.fields[title] == .string("new"))
        #expect(context.lastFailure(for: id) == nil)
    }

    @Test
    func saveReturnsInsertedRecordsInCanonicalOrder() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let context = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )
        let laterID = try CloudRecordIdentifier(recordName: "zzz", zone: zone)
        let earlierID = try CloudRecordIdentifier(recordName: "aaa", zone: zone)

        try context.insert(CloudRecordSnapshot(
            id: laterID,
            modelID: modelID,
            fields: [title: .string("later")]
        ))
        try context.insert(CloudRecordSnapshot(
            id: earlierID,
            modelID: modelID,
            fields: [title: .string("earlier")]
        ))

        let result = try await context.save()

        #expect(result.saved.map(\.id) == [earlierID, laterID])
    }

    @Test
    func lowLevelDiscardRefreshRejectsProjectedRequest() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-projected-discard", zone: zone)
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

        do {
            _ = try await context.refresh(
                CloudRecordFetchRequest(
                    modelID: modelID,
                    desiredFields: [title]
                ),
                discardLocalChanges: true
            )
            Issue.record("A low-level projected discard refresh must fail closed")
        } catch let error as CloudContextError {
            #expect(error == .partialRefreshRequiresFullFetch(modelID))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func ordinaryRefreshMatchesFetchMergeSemantics() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-ordinary-refresh", zone: zone)
        let cleanID = try CloudRecordIdentifier(recordName: "task-ordinary-refresh-clean", zone: zone)
        let initial = try CloudRecordSnapshot(
            id: id,
            modelID: modelID,
            changeTag: "c1",
            fields: [title: .string("server")]
        )
        let cleanInitial = try CloudRecordSnapshot(
            id: cleanID,
            modelID: modelID,
            changeTag: "c1",
            fields: [title: .string("server-clean")]
        )
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [initial, cleanInitial])
        let fetchContext = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )
        let refreshContext = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )
        let request = try CloudRecordFetchRequest(modelID: modelID)

        _ = try await fetchContext.fetch(request)
        _ = try await refreshContext.fetch(request)
        let localMutation = try CloudRecordMutation(
            id: id,
            modelID: modelID,
            values: [title: .string("local")],
            policy: .update(expectedChangeTag: "c1")
        )
        try fetchContext.stage(localMutation)
        try refreshContext.stage(localMutation)
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: id,
                modelID: modelID,
                values: [title: .string("remote")],
                policy: .update(expectedChangeTag: "c1")
            ), CloudRecordMutation(
                id: cleanID,
                modelID: modelID,
                values: [title: .string("remote-clean")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        let fetchedPage = try await fetchContext.fetch(request)
        let refreshedPage = try await refreshContext.refresh(
            request,
            discardLocalChanges: false
        )

        #expect(fetchedPage == refreshedPage)
        #expect(fetchContext.snapshot(for: id) == refreshContext.snapshot(for: id))
        #expect(fetchContext.baseline(for: id) == refreshContext.baseline(for: id))
        #expect(fetchContext.state(for: id) == refreshContext.state(for: id))
        #expect(fetchContext.snapshot(for: cleanID)?.fields[title] == .string("remote-clean"))
        #expect(refreshContext.snapshot(for: cleanID)?.fields[title] == .string("remote-clean"))
        #expect(fetchContext.baseline(for: cleanID) == refreshContext.baseline(for: cleanID))
        #expect(fetchContext.state(for: cleanID) == refreshContext.state(for: cleanID))
    }

    @Test
    func fetchDoesNotOverwriteLocalChangesAndRollbackRestoresBaseline() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-1", zone: zone)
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
        _ = try await context.fetch(CloudRecordFetchRequest(modelID: modelID))
        #expect(context.snapshot(for: id)?.fields[title] == .string("local"))
        #expect(context.state(for: id) == .dirty)

        context.discardChanges(for: id)
        #expect(context.snapshot(for: id)?.fields[title] == .string("server"))
        #expect(context.state(for: id) == .clean)
    }
}

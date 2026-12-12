import CKSwiftData
import Testing

@Suite("Overlapping fetches", .timeLimit(.minutes(1)))
@MainActor
struct OverlappingFetchTests {
    @Test
    func staleFetchCannotReplaceBaselineAfterConcurrentSave() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-stale-fetch", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.StaleFetch"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)

        let staleFetch = Task {
            _ = try await container.mainContext.fetch(descriptor)
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        model.title = "saved while fetch is in flight"
        let saved = try await container.mainContext.save()
        #expect(saved.saved.first?.changeTag == "c2")
        await pausingClient.release(.fetch(2))
        _ = try await staleFetch.value

        #expect(model.title == "saved while fetch is in flight")
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c2")
        #expect(try await container.mainContext.save().saved.isEmpty)
    }

    @Test
    func olderOverlappingFetchCannotReplaceNewerFetchBaseline() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-overlapping-fetch", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("old")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.OverlappingFetch"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)

        let olderFetch = Task {
            _ = try await container.mainContext.fetch(descriptor)
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        _ = try await base.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [titleField: .string("new")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )
        _ = try await container.mainContext.fetch(descriptor)
        #expect(model.title == "new")
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c2")

        await pausingClient.release(.fetch(2))
        _ = try await olderFetch.value
        #expect(model.title == "new")
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c2")
    }

    @Test
    func olderFetchFailureCannotReplaceNewerSuccess() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-overlapping-failure", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("old")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .conflictingPage])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.OverlappingFailure"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        _ = try await container.mainContext.fetch(descriptor)

        let olderFetch = Task {
            _ = try await container.mainContext.fetch(descriptor)
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        _ = try await base.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [titleField: .string("new")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )
        _ = try await container.mainContext.fetch(descriptor)
        #expect(container.recordContext.lastFailure(for: recordID) == nil)

        await pausingClient.release(.fetch(2))
        _ = try await olderFetch.value
        #expect(container.recordContext.lastFailure(for: recordID) == nil)
        #expect(container.recordContext.conflict(for: recordID) == nil)
    }

    @Test
    func olderNonAtomicSaveFailureCannotReplaceNewerSuccess() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-overlapping-save", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("old")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.OverlappingSave"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        model.title = "older local title"
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("local")],
            policy: .update(expectedChangeTag: "c1")
        ))

        let olderSave = Task {
            try await container.recordContext.save(atomic: false)
        }
        await pausingClient.waitUntilHeld(.modify(1))
        let newerResult = try await container.recordContext.save(atomic: false)
        #expect(newerResult.failures.isEmpty)
        #expect(container.recordContext.state(for: recordID) == .clean)
        await pausingClient.release(.modify(1))
        _ = try await olderSave.value

        #expect(container.recordContext.state(for: recordID) == .clean)
        #expect(container.recordContext.lastFailure(for: recordID) == nil)
        #expect(container.recordContext.conflict(for: recordID) == nil)
    }

    @Test
    func inFlightInsertSaveSurvivesNoOpFetch() async throws {
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let pausingClient = GatedCloudClient(base: client, holding: [.modify(1): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.InsertFetchRace"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = MacroCompileFixture()
        model.title = "local"
        try container.mainContext.insert(model)

        let saveTask = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        let fetched = try await container.mainContext.fetch(descriptor)
        #expect(fetched.models.contains { $0 === model })

        await pausingClient.release(.modify(1))
        _ = try await saveTask.value
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try container.mainContext.snapshot(for: model)?.changeTag != nil)
    }

    @Test
    func acceptedOldFetchCannotSuppressLaterSave() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-old-fetch-save", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.OldFetchSave"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let request = try CloudRecordFetchRequest(modelID: modelID, limit: 10)
        _ = try await container.recordContext.fetch(request)
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("local")],
            policy: .update(expectedChangeTag: "c1")
        ))

        let saveTask = Task {
            try await container.recordContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        container.recordContext.discardChanges(for: recordID)
        _ = try await container.recordContext.fetch(request)

        await pausingClient.release(.modify(1))
        _ = try await saveTask.value
        #expect(container.recordContext.state(for: recordID) == .clean)
        #expect(container.recordContext.snapshot(for: recordID)?.changeTag == "c2")
    }
}

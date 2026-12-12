import CKSwiftData
import Testing

@Suite("Local edits around a fetch", .timeLimit(.minutes(1)))
@MainActor
struct FetchEditInterleavingTests {
    @Test
    func fullFetchKeepsConflictForNewerEditOnDirtyFullBaseline() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-full-newer-conflict", zone: zone)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.FullNewerConflict"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("first local edit")],
            policy: .update(expectedChangeTag: "c1")
        ))
        model.title = "newer local edit"
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [titleField: .string("remote")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        _ = try await container.mainContext.fetch(descriptor)
        #expect(model.title == "newer local edit")
        do {
            _ = try await container.mainContext.save()
            Issue.record("A dirty full-baseline edit must retain optimistic conflict semantics")
        } catch let error as CloudModelError {
            #expect(error == .conflict(
                recordID,
                expectedChangeTag: "c1",
                actualChangeTag: "c2"
            ))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func fullFetchPreservesNewerDirtyEditWhenItMatchesServer() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-partial-matching-server", zone: zone)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [
                    titleField: .string("title"),
                    noteField: .string("note")
                ]
            )
        ])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.PartialMatchingServer"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        let fullDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(fullDescriptor)).models.first)
        model.title = "first local edit"
        _ = try await container.mainContext.fetch(
            CloudFetchDescriptor<MacroCompileFixture>(
                limit: 10,
                desiredFields: [titleField]
            )
        )
        model.title = "server title"
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [
                    titleField: .string("server title"),
                    noteField: .string("remote note")
                ],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        _ = try await container.mainContext.fetch(fullDescriptor)
        #expect(model.title == "server title")
        #expect(model.note == "remote note")
        #expect(try container.mainContext.state(for: model) == .dirty)
        let saved = try await container.mainContext.save()
        #expect(saved.saved.first?.fields[titleField] == .string("server title"))
        #expect(saved.saved.first?.fields[noteField] == .string("remote note"))
    }

    @Test
    func fetchIgnoresStaleEditAfterLocalDeleteDuringRequest() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-delete-during-fetch", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DeleteDuringFetch"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        model.title = "stale direct edit"

        let inFlight = Task {
            _ = try await container.mainContext.fetch(descriptor)
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        try container.mainContext.delete(model)
        await pausingClient.release(.fetch(2))
        _ = try await inFlight.value

        #expect(try container.mainContext.state(for: model) == .deleted)
        #expect(try await container.mainContext.save().deleted == [recordID])
    }

    @Test
    func fetchPreservesDirectModelEditBeforeSave() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-fetch-edit", zone: zone)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.FetchEdit"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        model.title = "local"

        // The second fetch must stage the direct setter before merging its
        // server snapshot, so the local value remains dirty and visible.
        _ = try await container.mainContext.fetch(descriptor)
        #expect(model.title == "local")
        #expect(try container.mainContext.state(for: model) == .dirty)
        #expect(try await container.mainContext.save().saved.first?.fields[titleField] == .string("local"))
    }

    @Test
    func fetchPreservesDirectModelEditMadeWhileRequestIsInFlight() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-fetch-in-flight", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.FetchInFlight"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let initial = try await container.mainContext.fetch(descriptor)
        let model = try #require(initial.models.first)

        let inFlight = Task {
            _ = try await container.mainContext.fetch(descriptor)
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        model.title = "during fetch"
        await pausingClient.release(.fetch(2))
        _ = try await inFlight.value

        #expect(model.title == "during fetch")
        #expect(try container.mainContext.state(for: model) == .dirty)
        #expect(try await container.mainContext.save().saved.first?.fields[titleField] == .string("during fetch"))
    }

    @Test
    func matchingServerValueDuringFetchDoesNotRemainDirty() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-fetch-matching-server", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("old")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.MatchingServer"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let initial = try await container.mainContext.fetch(descriptor)
        let model = try #require(initial.models.first)

        let inFlight = Task {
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
        model.title = "new"
        await pausingClient.release(.fetch(2))
        _ = try await inFlight.value

        #expect(model.title == "new")
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try await container.mainContext.save().saved.isEmpty)
    }
}

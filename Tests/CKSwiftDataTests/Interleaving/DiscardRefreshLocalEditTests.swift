import CKSwiftData
import Testing

@Suite("Local edits around a discard refresh", .timeLimit(.minutes(1)))
@MainActor
struct DiscardRefreshLocalEditTests {
    @Test
    func discardRefreshPreservesNewerEditMadeWhileRequestIsInFlight() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-discard-in-flight", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardInFlight"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let initial = try await container.mainContext.fetch(descriptor)
        let model = try #require(initial.models.first)

        let inFlight = Task {
            _ = try await container.mainContext.refresh(
                descriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        model.title = "during discard refresh"
        await pausingClient.release(.fetch(2))
        _ = try await inFlight.value

        #expect(model.title == "during discard refresh")
        #expect(try container.mainContext.state(for: model) == .dirty)
        #expect(try await container.mainContext.save().saved.first?.fields[titleField] == .string("during discard refresh"))
    }

    @Test
    func discardRefreshPreservesNewerEditForDirtyModel() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-discard-dirty-in-flight", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardDirtyInFlight"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let initial = try await container.mainContext.fetch(descriptor)
        let model = try #require(initial.models.first)
        model.title = "before refresh"
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("before refresh")],
            policy: .update(expectedChangeTag: "c1")
        ))
        #expect(try container.mainContext.state(for: model) == .dirty)

        let inFlight = Task {
            _ = try await container.mainContext.refresh(
                descriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        model.title = "during dirty discard refresh"
        await pausingClient.release(.fetch(2))
        _ = try await inFlight.value

        #expect(model.title == "during dirty discard refresh")
        #expect(try container.mainContext.state(for: model) == .dirty)
        #expect(try await container.mainContext.save().saved.first?.fields[titleField] == .string("during dirty discard refresh"))
    }

    @Test
    func discardRefreshPreservesDeleteMadeWhileRequestIsInFlight() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-discard-delete-in-flight", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardDeleteInFlight"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let initial = try await container.mainContext.fetch(descriptor)
        let model = try #require(initial.models.first)

        let inFlight = Task {
            _ = try await container.mainContext.refresh(
                descriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        try container.mainContext.delete(model)
        await pausingClient.release(.fetch(2))
        _ = try await inFlight.value

        #expect(try container.mainContext.state(for: model) == .deleted)
        let saved = try await container.mainContext.save()
        #expect(saved.deleted == [recordID])
    }

    @Test
    func discardRefreshMaterializesRemoteAfterTypedInsertedIDCollision() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let model = MacroCompileFixture()
        let recordID = try CloudRecordIdentifier(recordName: model.recordID.recordName, zone: zone)
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("remote")]
            )
        ])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.TypedCollision"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        try container.mainContext.insert(model)
        _ = try await container.mainContext.refresh(
            CloudFetchDescriptor<MacroCompileFixture>(limit: 10),
            discardLocalChanges: true
        )

        #expect(model.title == "remote")
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try container.mainContext.snapshot(for: model)?.fields[titleField] == .string("remote"))
    }

    @Test
    func editDuringSaveRemainsDirtyAfterOlderRequestCompletes() async throws {
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let pausingClient = GatedCloudClient(base: client, holding: [.modify(1): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.Race"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let model = MacroCompileFixture()
        model.title = "before"
        try container.mainContext.insert(model)

        let saveTask = Task { try await container.mainContext.save() }
        await pausingClient.waitUntilHeld(.modify(1))
        model.title = "during"
        await pausingClient.release(.modify(1))
        _ = try await saveTask.value

        #expect(model.title == "during")
        #expect(try container.mainContext.state(for: model) == .dirty)
        #expect(try container.mainContext.snapshot(for: model)?.fields[
            CloudFieldIdentifier("title")
        ] == .string("during"))
    }
}

import CKSwiftData
import Testing

@Suite("Discard refresh against concurrent requests", .timeLimit(.minutes(1)))
@MainActor
struct DiscardRefreshOrderingTests {
    @Test
    func discardRefreshCannotBeSupersededByOverlappingFetch() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-discard-priority", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardPriority"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        model.title = "local"
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("local")],
            policy: .update(expectedChangeTag: "c1")
        ))

        let discard = Task {
            _ = try await container.mainContext.refresh(
                descriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        _ = try await container.mainContext.fetch(descriptor)
        await pausingClient.release(.fetch(2))
        _ = try await discard.value

        #expect(model.title == "server")
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try container.mainContext.snapshot(for: model)?.fields[titleField] == .string("server"))
    }

    @Test
    func discardRefreshDoesNotDetachOverlappingDifferentModelFetch() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let secondaryModelID = try SecondaryCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let firstID = try CloudRecordIdentifier(recordName: "task-cross-model-discard", zone: zone)
        let secondID = try CloudRecordIdentifier(recordName: "secondary-cross-model-discard", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: firstID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("first")]
            ),
            CloudRecordSnapshot(
                id: secondID,
                modelID: secondaryModelID,
                changeTag: "c2",
                fields: [titleField: .string("second")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [
                MacroCompileFixture.cloudModelSchema(),
                SecondaryCompileFixture.cloudModelSchema()
            ]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.CrossModelDiscard"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let firstDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let secondDescriptor = try CloudFetchDescriptor<SecondaryCompileFixture>(limit: 10)
        _ = try await container.mainContext.fetch(firstDescriptor)

        let discard = Task {
            _ = try await container.mainContext.refresh(
                firstDescriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        let secondPage = try await container.mainContext.fetch(secondDescriptor)
        let secondModel = try #require(secondPage.models.first)
        #expect(try container.mainContext.state(for: secondModel) == .clean)

        await pausingClient.release(.fetch(2))
        _ = try await discard.value
        #expect(try container.mainContext.state(for: secondModel) == .clean)
    }

    @Test
    func discardRefreshDropsOlderFieldsFromOverlappingTypedFetch() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-discard-overlap-fields", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [
                    titleField: .string("server title"),
                    noteField: .string("server note")
                ]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardOverlapFields"),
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
            values: [titleField: .string("older local title")],
            policy: .update(expectedChangeTag: "c1")
        ))

        let discard = Task {
            _ = try await container.mainContext.refresh(
                descriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        model.note = "newer note"
        _ = try await container.mainContext.fetch(descriptor)
        await pausingClient.release(.fetch(2))
        _ = try await discard.value

        #expect(model.title == "server title")
        #expect(model.note == "newer note")
        #expect(try container.mainContext.state(for: model) == .dirty)
    }

    @Test
    func discardRefreshCannotOverwriteNewerSuccessfulSave() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-discard-save-order", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardSaveOrder"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        model.title = "local"
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("local")],
            policy: .update(expectedChangeTag: "c1")
        ))

        let discard = Task {
            _ = try await container.mainContext.refresh(
                descriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        let saved = try await container.mainContext.save()
        #expect(saved.saved.first?.changeTag == "c2")
        await pausingClient.release(.fetch(2))
        _ = try await discard.value

        #expect(model.title == "local")
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c2")
    }

    @Test
    func staleSaveCannotOverwriteDiscardRefreshSnapshot() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-stale-save-discard", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.StaleSaveDiscard"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        model.title = "local"

        let saveTask = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        let external = try await base.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [titleField: .string("external")],
                policy: .upsert
            )],
            deleting: [],
            atomic: true
        )
        #expect(external.saved.first?.fields[titleField] == .string("external"))

        _ = try await container.mainContext.refresh(
            descriptor,
            discardLocalChanges: true
        )
        #expect(model.title == "external")
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c3")

        await pausingClient.release(.modify(1))
        _ = try await saveTask.value

        #expect(model.title == "external")
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c3")
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try await container.mainContext.save().saved.isEmpty)
    }
}

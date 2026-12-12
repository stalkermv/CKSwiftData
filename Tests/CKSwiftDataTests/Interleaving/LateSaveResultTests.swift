import CKSwiftData
import Testing

@Suite("Save results that arrive late", .timeLimit(.minutes(1)))
@MainActor
struct LateSaveResultTests {
    @Test
    func typedSaveDoesNotRestageStaleSavedOutcome() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-typed-save-generation", zone: zone)
        let pausingClient = try GatedCloudClient(base: UpsertCloudClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                fields: [titleField: .string("server")]
            )
        ]), holding: [.modify(1): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.TypedSaveGeneration"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let model = try #require(try await (container.mainContext.fetch(
            CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        )).models.first)
        model.title = "first value"

        let olderSave = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        model.title = "second value"
        let newerResult = try await container.mainContext.save()
        #expect(newerResult.saved.first?.fields[titleField] == .string("second value"))

        await pausingClient.release(.modify(1))
        _ = try await olderSave.value
        #expect(model.title == "second value")
        #expect(try container.mainContext.state(for: model) == .clean)
        let retry = try await container.mainContext.save()
        #expect(retry.saved.isEmpty)
    }

    @Test
    func staleSaveCannotOverwriteNewerOrdinaryFetchSnapshot() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-stale-save-fetch", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.StaleSaveFetch"),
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

        try container.mainContext.rollback()
        _ = try await container.mainContext.fetch(descriptor)
        #expect(model.title == "external")
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c3")

        await pausingClient.release(.modify(1))
        _ = try await saveTask.value

        #expect(model.title == "external")
        #expect(try container.mainContext.snapshot(for: model)?.changeTag == "c3")
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try await container.mainContext.save().saved.isEmpty)
    }

    @Test
    func staleSaveCannotOverwriteNewerFetchAfterNewerMutation() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-stale-save-newer-mutation", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.StaleSaveNewerMutation"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let request = try CloudRecordFetchRequest(modelID: modelID, limit: 10)
        _ = try await container.recordContext.fetch(request)
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("older local")],
            policy: .update(expectedChangeTag: "c1")
        ))

        let saveTask = Task {
            try await container.recordContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        container.recordContext.discardChanges(for: recordID)
        _ = try await base.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [titleField: .string("newer remote")],
                policy: .upsert
            )],
            deleting: [],
            atomic: true
        )
        _ = try await container.recordContext.fetch(request)
        #expect(container.recordContext.snapshot(for: recordID)?.changeTag == "c3")

        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("newer local")],
            policy: .update(expectedChangeTag: "c3")
        ))
        await pausingClient.release(.modify(1))
        _ = try await saveTask.value

        #expect(container.recordContext.baseline(for: recordID)?.changeTag == "c3")
        #expect(container.recordContext.snapshot(for: recordID)?.changeTag == "c3")
        #expect(container.recordContext.state(for: recordID) == .dirty)
        let retry = try await container.recordContext.save()
        #expect(retry.failures.isEmpty)
        #expect(retry.saved.first?.changeTag == "c4")
    }

    @Test
    func projectedOldFetchDoesNotSuppressInFlightSave() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-projected-old-save", zone: zone)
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
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.ProjectedOldSave"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let request = try CloudRecordFetchRequest(modelID: modelID, limit: 10)
        _ = try await container.recordContext.fetch(request)
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("local title")],
            policy: .update(expectedChangeTag: "c1")
        ))

        let saveTask = Task {
            try await container.recordContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        container.recordContext.discardChanges(for: recordID)
        _ = try await container.recordContext.fetch(
            CloudRecordFetchRequest(
                modelID: modelID,
                limit: 10,
                desiredFields: [titleField]
            )
        )
        #expect(container.recordContext.snapshot(for: recordID)?.changeTag == "c1")
        #expect(container.recordContext.snapshot(for: recordID)?.isPartial == true)

        await pausingClient.release(.modify(1))
        _ = try await saveTask.value
        #expect(container.recordContext.state(for: recordID) == .clean)
        #expect(container.recordContext.snapshot(for: recordID)?.changeTag == "c2")
        #expect(container.recordContext.snapshot(for: recordID)?.isPartial == false)
    }

    @Test
    func staleSaveFailureCannotBlockOlderSuccessfulSave() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-stale-save-failure", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("server")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .request, .modify(2): .rejection])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.StaleSaveFailure"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let request = try CloudRecordFetchRequest(modelID: modelID, limit: 10)
        _ = try await container.recordContext.fetch(request)
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("first")],
            policy: .update(expectedChangeTag: "c1")
        ))
        let olderSave = Task {
            try await container.recordContext.save(atomic: false)
        }
        await pausingClient.waitUntilHeld(.modify(1))

        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("second")],
            policy: .update(expectedChangeTag: "c1")
        ))
        let newerSave = Task {
            try await container.recordContext.save(atomic: false)
        }
        await pausingClient.waitUntilHeld(.modify(2))
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("third")],
            policy: .update(expectedChangeTag: "c1")
        ))
        await pausingClient.release(.modify(2))
        let failure = try await newerSave.value
        #expect(failure.failures.count == 1)
        #expect(container.recordContext.lastFailure(for: recordID) == nil)

        await pausingClient.release(.modify(1))
        _ = try await olderSave.value
        #expect(container.recordContext.baseline(for: recordID)?.changeTag == "c2")
        #expect(container.recordContext.state(for: recordID) == .dirty)
        let retry = try await container.recordContext.save()
        #expect(retry.failures.isEmpty)
        #expect(retry.saved.first?.changeTag == "c3")
    }
}

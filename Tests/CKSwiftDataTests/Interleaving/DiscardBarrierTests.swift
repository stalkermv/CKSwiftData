import CKSwiftData
import Testing

@Suite("Discard barriers", .timeLimit(.minutes(1)))
@MainActor
struct DiscardBarrierTests {
    @Test
    func skippedStaleSaveCannotBlockNewerDiscardRefresh() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-save-generation-bookkeeping", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("initial")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .response, .fetch(3): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.SaveGenerationBookkeeping"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let request = try CloudRecordFetchRequest(modelID: modelID, limit: 10)
        _ = try await container.recordContext.fetch(request)
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("old save")],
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
                values: [titleField: .string("fetch version")],
                policy: .upsert
            )],
            deleting: [],
            atomic: true
        )
        _ = try await container.recordContext.fetch(request)
        _ = try await base.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [titleField: .string("discard version")],
                policy: .upsert
            )],
            deleting: [],
            atomic: true
        )

        let discardTask = Task {
            try await container.recordContext.refresh(
                request,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(3))
        await pausingClient.release(.modify(1))
        _ = try await saveTask.value
        await pausingClient.release(.fetch(3))
        _ = try await discardTask.value

        #expect(container.recordContext.snapshot(for: recordID)?.changeTag == "c4")
        #expect(container.recordContext.snapshot(for: recordID)?.fields[titleField] == .string("discard version"))
        #expect(container.recordContext.state(for: recordID) == .clean)
    }

    @Test
    func projectedFetchOfInsertedVersionDoesNotSuppressSaveResult() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-insert-projected-version", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.InsertProjectedVersion"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        try container.recordContext.insert(CloudRecordSnapshot(
            id: recordID,
            modelID: modelID,
            fields: [titleField: .string("inserted")]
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
        #expect(container.recordContext.snapshot(for: recordID)?.changeTag == "c1")
        #expect(container.recordContext.snapshot(for: recordID)?.isPartial == false)
    }

    @Test
    func discardBarrierDoesNotDetachAnotherPageOfTheSameModel() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let firstID = try CloudRecordIdentifier(recordName: "task-page-a", zone: zone)
        let secondID = try CloudRecordIdentifier(recordName: "task-page-b", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: firstID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("first")]
            ),
            CloudRecordSnapshot(
                id: secondID,
                modelID: modelID,
                changeTag: "c2",
                fields: [titleField: .string("second")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.fetch(2): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardPageScope"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let firstDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 1)
        let firstPage = try await container.mainContext.fetch(firstDescriptor)
        let cursor = try #require(firstPage.nextCursor)

        let discard = Task {
            _ = try await container.mainContext.refresh(
                firstDescriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        let secondDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(
            limit: 1,
            cursor: cursor
        )
        let secondPage = try await container.mainContext.fetch(secondDescriptor)
        let secondModel = try #require(secondPage.models.first)
        #expect(secondModel.title == "second")
        #expect(try container.mainContext.state(for: secondModel) == .clean)

        await pausingClient.release(.fetch(2))
        _ = try await discard.value
        #expect(try container.mainContext.state(for: secondModel) == .clean)
    }

    @Test
    func detachDuringDiscardRefreshRemainsDetached() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-detach-discard", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DetachDiscard"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)

        let refresh = Task {
            _ = try await container.mainContext.refresh(
                descriptor,
                discardLocalChanges: true
            )
        }
        await pausingClient.waitUntilHeld(.fetch(2))
        try container.recordContext.detach(recordID)
        await pausingClient.release(.fetch(2))
        _ = try await refresh.value

        #expect(try container.mainContext.state(for: model) == .detached)
        #expect(try container.mainContext.snapshot(for: model) == nil)
    }

    @Test
    func discardDropsCleanEquivalentOverlappingMutation() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-discard-noop", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DiscardNoop"),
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
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [noteField: .string("newer note")],
            policy: .update(expectedChangeTag: "c1")
        ))
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [noteField: .string("server note")],
            policy: .update(expectedChangeTag: "c1")
        ))
        await pausingClient.release(.fetch(2))
        _ = try await discard.value

        #expect(container.recordContext.snapshot(for: recordID)?.fields[titleField] == .string("server title"))
        #expect(container.recordContext.snapshot(for: recordID)?.fields[noteField] == .string("server note"))
        #expect(container.recordContext.state(for: recordID) == .clean)
        #expect(try await container.recordContext.save().saved.isEmpty)
    }
}

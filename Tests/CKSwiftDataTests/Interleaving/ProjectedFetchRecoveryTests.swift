import CKSwiftData
import Testing

@Suite("Full fetch after a projected fetch", .timeLimit(.minutes(1)))
@MainActor
struct ProjectedFetchRecoveryTests {
    @Test
    func fullRefreshClearsRemoteOptionalField() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-refresh", zone: zone)
        let initial = try CloudRecordSnapshot(
            id: recordID,
            modelID: modelID,
            changeTag: "c1",
            fields: [
                titleField: .string("title"),
                noteField: .string("old")
            ]
        )
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [initial])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.Refresh"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let page = try await container.mainContext.fetch(descriptor)
        let model = try #require(page.models.first)
        #expect(model.note == "old")

        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                removedFields: [noteField],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )
        _ = try await container.mainContext.refresh(descriptor)

        #expect(model.note == nil)
        #expect(try container.mainContext.snapshot(for: model)?.fields[noteField] == nil)
    }

    @Test
    func typedSaveRequiresFullRefreshAfterProjectedFetch() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-partial", zone: zone)
        let initial = try CloudRecordSnapshot(
            id: recordID,
            modelID: modelID,
            changeTag: "c1",
            fields: [
                titleField: .string("title"),
                noteField: .string("old note")
            ]
        )
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [initial])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.Partial"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        let fullDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(fullDescriptor)).models.first)
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [noteField: .string("remote note")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        let projectedDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(
            limit: 10,
            desiredFields: [titleField]
        )
        _ = try await container.mainContext.fetch(projectedDescriptor)
        do {
            _ = try await container.mainContext.refresh(
                projectedDescriptor,
                discardLocalChanges: true
            )
            Issue.record("Discarding local changes from a projected refresh must fail closed")
        } catch let error as CloudContextError {
            #expect(error == .partialRefreshRequiresFullFetch(modelID))
        } catch {
            Issue.record("Unexpected projected refresh error: \(error)")
        }
        model.title = "local title"

        do {
            _ = try await container.mainContext.save()
            Issue.record("A typed full-model save after a projected fetch must require a full refresh")
        } catch let error as CloudContextError {
            #expect(error == .partialSnapshotRequiresFullFetch(recordID))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func fullFetchRebasesEditAfterProjectedFetch() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-partial-rebase", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.PartialRebase"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        let fullDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(fullDescriptor)).models.first)
        _ = try await container.mainContext.fetch(
            CloudFetchDescriptor<MacroCompileFixture>(
                limit: 10,
                desiredFields: [titleField]
            )
        )
        model.title = "local"
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [noteField: .string("remote note")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        _ = try await container.mainContext.fetch(fullDescriptor)
        #expect(model.title == "local")
        #expect(model.note == "remote note")
        #expect(try container.mainContext.state(for: model) == .dirty)
        let saved = try await container.mainContext.save()
        #expect(saved.saved.first?.fields[titleField] == .string("local"))
        #expect(saved.saved.first?.fields[noteField] == .string("remote note"))
    }

    @Test
    func fullFetchRecoversEditMadeBeforeProjectedFetch() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-partial-before-edit", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.PartialBeforeEdit"),
                location: .privateDatabase(.default)
            ),
            client: client
        )
        let fullDescriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(fullDescriptor)).models.first)
        model.title = "local before projection"
        _ = try await container.mainContext.fetch(
            CloudFetchDescriptor<MacroCompileFixture>(
                limit: 10,
                desiredFields: [titleField]
            )
        )
        #expect(try container.mainContext.state(for: model) == .dirty)
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [noteField: .string("remote note")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        _ = try await container.mainContext.fetch(fullDescriptor)
        #expect(model.title == "local before projection")
        #expect(model.note == "remote note")
        #expect(try container.mainContext.state(for: model) == .dirty)
        let saved = try await container.mainContext.save()
        #expect(saved.saved.first?.fields[titleField] == .string("local before projection"))
        #expect(saved.saved.first?.fields[noteField] == .string("remote note"))
    }

    @Test
    func fullFetchPreservesNewerEditAfterProjectedRecovery() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let noteField = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-partial-newer-edit", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.PartialNewerEdit"),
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
        #expect(try container.mainContext.state(for: model) == .dirty)
        model.title = "newer local edit"
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: recordID,
                modelID: modelID,
                values: [noteField: .string("remote note")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        _ = try await container.mainContext.fetch(fullDescriptor)
        #expect(model.title == "newer local edit")
        #expect(model.note == "remote note")
        #expect(try container.mainContext.state(for: model) == .dirty)
        let saved = try await container.mainContext.save()
        #expect(saved.saved.first?.fields[titleField] == .string("newer local edit"))
        #expect(saved.saved.first?.fields[noteField] == .string("remote note"))
    }
}

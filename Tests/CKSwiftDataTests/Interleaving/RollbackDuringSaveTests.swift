import CKSwiftData
import Testing

@Suite("Rollback during an in-flight save", .timeLimit(.minutes(1)))
@MainActor
struct RollbackDuringSaveTests {
    @Test
    func rollbackAfterAppliedDeleteDoesNotLeaveGhostSnapshot() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-delete-rollback", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DeleteRollback"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let request = try CloudRecordFetchRequest(modelID: modelID, limit: 10)
        _ = try await container.recordContext.fetch(request)
        try container.recordContext.delete(recordID)

        let deleteTask = Task {
            try await container.recordContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        container.recordContext.discardChanges(for: recordID)
        #expect(container.recordContext.state(for: recordID) == .clean)

        await pausingClient.release(.modify(1))
        _ = try await deleteTask.value
        #expect(container.recordContext.state(for: recordID) == .deleted)
        #expect(container.recordContext.snapshot(for: recordID) == nil)
        #expect(container.recordContext.baseline(for: recordID) == nil)
    }

    @Test
    func directEditAfterRollbackOfAppliedDeleteIsRecreated() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-delete-direct-revival", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DeleteDirectRevival"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        try container.mainContext.delete(model)

        let deleteTask = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        try container.mainContext.rollback()
        model.title = "revived"

        await pausingClient.release(.modify(1))
        _ = try await deleteTask.value
        let retry = try await container.mainContext.save()
        #expect(retry.failures.isEmpty)
        #expect(retry.saved.first?.fields[titleField] == .string("revived"))
        #expect(try container.mainContext.state(for: model) == .clean)
    }

    @Test
    func rollbackRestorationBeforeAppliedDeleteDoesNotRecreateWithoutNewEdit() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-delete-rollback-restoration", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DeleteRollbackRestoration"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        model.title = "unsaved before delete"
        try container.mainContext.delete(model)

        let deleteTask = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        try container.mainContext.rollback()
        #expect(model.title == "server")

        await pausingClient.release(.modify(1))
        _ = try await deleteTask.value
        #expect(try container.mainContext.state(for: model) == .deleted)
        #expect(try await container.mainContext.save().saved.isEmpty)
    }

    @Test
    func rollbackMetadataIsReclaimedAfterDeletedModelLeavesIdentityMap() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-delete-rollback-metadata", zone: zone)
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
                containerIdentifier: CloudContainerIdentifier("iCloud.example.DeleteRollbackMetadata"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        try container.mainContext.delete(model)

        let deleteTask = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        try container.mainContext.rollback()
        await pausingClient.release(.modify(1))
        _ = try await deleteTask.value

        let generations = Mirror(reflecting: container.mainContext).children.first {
            $0.label == "rollbackGenerations"
        }?.value as? [CloudRecordIdentifier: UInt64]
        let restoredFields = Mirror(reflecting: container.mainContext).children.first {
            $0.label == "rollbackRestoredFields"
        }?.value as? [
            CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]
        ]
        #expect(generations?.isEmpty == true)
        #expect(restoredFields?.isEmpty == true)
    }

    @Test
    func staleTypedDeleteCannotRemoveRecreatedModel() async throws {
        let modelID = try MacroCompileFixture.cloudModelIdentifier()
        let titleField = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("_defaultZone")
        let recordID = try CloudRecordIdentifier(recordName: "task-stale-delete", zone: zone)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [
            CloudRecordSnapshot(
                id: recordID,
                modelID: modelID,
                changeTag: "c1",
                fields: [titleField: .string("old")]
            )
        ])
        let pausingClient = GatedCloudClient(base: base, holding: [.modify(1): .response])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.StaleDelete"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let model = try #require(try await (container.mainContext.fetch(descriptor)).models.first)
        try container.mainContext.delete(model)
        let olderDelete = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))

        container.recordContext.discardChanges(for: recordID)
        try container.recordContext.stage(CloudRecordMutation(
            id: recordID,
            modelID: modelID,
            values: [titleField: .string("recreated")],
            policy: .upsert
        ))
        _ = try await container.recordContext.save()
        #expect(container.recordContext.snapshot(for: recordID)?.fields[titleField] == .string("recreated"))
        try model.applyCloudRecordSnapshot(#require(container.recordContext.snapshot(for: recordID)))
        await pausingClient.release(.modify(1))
        _ = try await olderDelete.value
        #expect(container.recordContext.snapshot(for: recordID)?.fields[titleField] == .string("recreated"))

        let fetched = try await container.mainContext.fetch(descriptor)
        let refetched = try #require(fetched.models.first)
        #expect(refetched === model)
        #expect(refetched.title == "recreated")
        #expect(try container.mainContext.state(for: model) == .clean)
    }

    @Test
    func rollbackDuringInFlightInsertSaveReattachesSuccessfulResult() async throws {
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let pausingClient = GatedCloudClient(base: client, holding: [.modify(1): .request])
        let container = try CloudModelContainer(
            schema: CloudSchema(models: [MacroCompileFixture.cloudModelSchema()]),
            configuration: CloudStoreConfiguration(
                containerIdentifier: CloudContainerIdentifier("iCloud.example.RollbackInsert"),
                location: .privateDatabase(.default)
            ),
            client: pausingClient
        )
        let model = MacroCompileFixture()
        model.title = "before"
        try container.mainContext.insert(model)

        let saveTask = Task {
            try await container.mainContext.save()
        }
        await pausingClient.waitUntilHeld(.modify(1))
        try container.mainContext.rollback()
        #expect(try container.mainContext.state(for: model) == .detached)

        await pausingClient.release(.modify(1))
        let result = try await saveTask.value
        #expect(result.saved.count == 1)
        #expect(try container.mainContext.state(for: model) == .clean)
        #expect(try container.mainContext.snapshot(for: model)?.changeTag != nil)

        model.title = "after"
        let retry = try await container.mainContext.save()
        #expect(retry.saved.count == 1)
        #expect(try container.mainContext.state(for: model) == .clean)
    }
}

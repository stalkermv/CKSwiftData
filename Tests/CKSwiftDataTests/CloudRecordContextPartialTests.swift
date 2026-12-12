import CKSwiftData
import Testing

@Suite("CloudRecordContext partial and pending writes")
@MainActor
struct CloudRecordContextPartialTests {
    @Test
    func partialFetchMergesKnownFieldsAndKeepsLowLevelMutationScoped() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let note = try CloudFieldIdentifier("note")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-1", zone: zone)
        let schema = try CloudSchema(models: [
            CloudModelSchema(
                id: modelID,
                recordType: modelID,
                fields: [
                    .attribute(CloudAttributeSchema(
                        id: title,
                        recordName: title,
                        kind: .scalar
                    )),
                    .attribute(CloudAttributeSchema(
                        id: note,
                        recordName: note,
                        kind: .scalar
                    ))
                ]
            )
        ])
        let initial = try CloudRecordSnapshot(
            id: id,
            modelID: modelID,
            changeTag: "c1",
            fields: [
                title: .string("old title"),
                note: .string("old note")
            ]
        )
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient(initial: [initial])
        let context = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )

        _ = try await context.fetch(CloudRecordFetchRequest(modelID: modelID))
        _ = try await client.modify(
            saving: [CloudRecordMutation(
                id: id,
                modelID: modelID,
                values: [note: .string("remote note")],
                policy: .update(expectedChangeTag: "c1")
            )],
            deleting: [],
            atomic: true
        )

        _ = try await context.fetch(
            CloudRecordFetchRequest(modelID: modelID, desiredFields: [title])
        )
        let projected = try #require(context.snapshot(for: id))
        let baseline = try #require(context.baseline(for: id))
        #expect(projected.fields[title] == .string("old title"))
        #expect(projected.fields[note] == .string("old note"))
        #expect(projected.changeTag == "c2")
        #expect(projected.isPartial)
        #expect(baseline.fields[note] == .string("old note"))
        #expect(baseline.isPartial)

        // A low-level partial mutation is safe: only its explicit field is
        // sent, so the concurrently changed remote note is preserved.
        try context.stage(
            CloudRecordMutation(
                id: id,
                modelID: modelID,
                values: [title: .string("new title")],
                policy: .update(expectedChangeTag: "c2")
            )
        )
        let result = try await context.save()
        #expect(result.failures.isEmpty)
        let full = try await client.fetch(CloudRecordFetchRequest(modelID: modelID))
        #expect(full.snapshots.first?.fields[title] == .string("new title"))
        #expect(full.snapshots.first?.fields[note] == .string("remote note"))
    }

    @Test
    func partialSaveKeepsFailedRecordsDirtyForAnExplicitRetry() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let existingID = try CloudRecordIdentifier(recordName: "task-1", zone: zone)
        let missingID = try CloudRecordIdentifier(recordName: "missing", zone: zone)
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let initial = try CloudRecordSnapshot(
            id: existingID,
            modelID: modelID,
            changeTag: "c1",
            fields: [title: .string("old")]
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
                id: existingID,
                modelID: modelID,
                values: [title: .string("new")],
                policy: .update(expectedChangeTag: "wrong")
            )
        )
        try context.insert(
            CloudRecordSnapshot(
                id: missingID,
                modelID: modelID,
                fields: [title: .string("inserted")]
            )
        )

        let result = try await context.save(atomic: false)
        #expect(result.saved.map(\.id) == [missingID])
        #expect(result.failures.count == 1)
        #expect(context.state(for: existingID) == .dirty)
        #expect(context.lastFailure(for: existingID) != nil)
        #expect(context.state(for: missingID) == .clean)
    }

    @Test
    func upsertRejectsMissingRequiredFieldsBeforeCreatingARecord() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-upsert", zone: zone)
        let context = try CloudRecordContext(
            schema: CloudSchema(modelID: modelID, requiredField: title),
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        )

        do {
            _ = try await context.store.modify(
                saving: [CloudRecordMutation(
                    id: id,
                    modelID: modelID,
                    policy: .upsert
                )],
                deleting: []
            )
            Issue.record("An upsert must not create a record without required fields")
        } catch let error as CloudModelError {
            #expect(error == .invalidRequest("required field title is missing for upsert"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func lowLevelEditDuringSaveRebasesThePendingWritePolicy() async throws {
        let modelID = try CloudModelIdentifier("Task")
        let title = try CloudFieldIdentifier("title")
        let zone = try CloudZoneIdentifier("private")
        let id = try CloudRecordIdentifier(recordName: "task-rebase", zone: zone)
        let schema = try CloudSchema(modelID: modelID, requiredField: title)
        let base = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let client = GatedCloudClient(base: base, holding: [.modify(1): .request])
        let context = try CloudRecordContext(
            schema: schema,
            configuration: CloudStoreConfiguration.privateTestZone(),
            client: client
        )
        try context.insert(CloudRecordSnapshot(
            id: id,
            modelID: modelID,
            fields: [title: .string("before")]
        ))

        let firstSave = Task { try await context.save() }
        await client.waitUntilHeld(.modify(1))
        try context.stage(CloudRecordMutation(
            id: id,
            modelID: modelID,
            values: [title: .string("after")],
            policy: .insert
        ))
        await client.release(.modify(1))
        let firstResult = try await firstSave.value
        #expect(firstResult.saved.first?.fields[title] == .string("before"))

        let secondResult = try await context.save()
        #expect(secondResult.failures.isEmpty)
        #expect(secondResult.saved.first?.fields[title] == .string("after"))
        #expect(context.state(for: id) == .clean)
    }
}

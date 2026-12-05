import CKSwiftData

/// An in-memory store that applies every mutation as an upsert, whatever its policy.
actor UpsertCloudClient: CloudDatabaseClient {
    private var records: [CloudRecordIdentifier: CloudRecordSnapshot]
    private var nextChangeTag = 0

    init(initial: [CloudRecordSnapshot]) {
        records = Dictionary(uniqueKeysWithValues: initial.map { ($0.id, $0) })
    }

    func fetch(_ request: CloudRecordFetchRequest) async throws -> CloudRecordPage {
        try CloudRecordPage(
            snapshots: records.values
                .filter { $0.modelID == request.modelID }
                .sorted { $0.id.recordName < $1.id.recordName }
        )
    }

    func modify(
        saving mutations: [CloudRecordMutation],
        deleting recordIDs: [CloudRecordIdentifier],
        atomic: Bool
    ) async throws -> CloudModifyResult {
        var saved = [CloudRecordSnapshot]()
        for mutation in mutations {
            var fields = records[mutation.id]?.fields ?? [:]
            for fieldID in mutation.removedFields {
                fields.removeValue(forKey: fieldID)
            }
            fields.merge(mutation.values) { _, incoming in incoming }
            nextChangeTag += 1
            let snapshot = try CloudRecordSnapshot(
                id: mutation.id,
                modelID: mutation.modelID,
                changeTag: "c\(nextChangeTag)",
                fields: fields
            )
            records[mutation.id] = snapshot
            saved.append(snapshot)
        }
        var deleted = [CloudRecordIdentifier]()
        for id in recordIDs {
            guard records.removeValue(forKey: id) != nil else { continue }
            deleted.append(id)
        }
        return try CloudModifyResult(saved: saved, deleted: deleted)
    }
}

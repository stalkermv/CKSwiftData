import Foundation

extension CloudRecordContext {
    public func conflict(for id: CloudRecordIdentifier) -> CloudRecordConflict? {
        conflicts[id]
    }

    /// Applies an explicit conflict decision. No merge policy is hidden in the
    /// context: callers choose server, client, or a complete replacement
    /// mutation and can then call `save` again.
    public func resolveConflict(
        for id: CloudRecordIdentifier,
        using resolution: CloudConflictResolution
    ) throws {
        guard let conflict = conflicts[id] else {
            throw CloudContextError.missingConflictServerSnapshot(id)
        }
        switch resolution {
        case .useServer:
            guard let server = conflict.server else {
                snapshots.removeValue(forKey: id)
                baselines.removeValue(forKey: id)
                stagedMutations.removeValue(forKey: id)
                stagedDeletes.remove(id)
                states[id] = .deleted
                failures.removeValue(forKey: id)
                conflicts.removeValue(forKey: id)
                bumpRevision(for: id)
                return
            }
            snapshots[id] = server
            baselines[id] = server
            stagedMutations.removeValue(forKey: id)
            stagedDeletes.remove(id)
            states[id] = .clean
            failures.removeValue(forKey: id)
            conflicts.removeValue(forKey: id)
            bumpRevision(for: id)
        case .useClient:
            let client = conflict.client
            stagedMutations.removeValue(forKey: id)
            stagedDeletes.remove(id)
            let mutation: CloudRecordMutation
            if let server = conflict.server {
                guard let changeTag = server.changeTag else {
                    throw CloudContextError.missingConflictServerSnapshot(id)
                }
                let removed = Set(server.fields.keys).subtracting(client.fields.keys)
                mutation = try CloudRecordMutation(
                    id: id,
                    modelID: client.modelID,
                    values: client.fields,
                    removedFields: removed,
                    policy: .update(expectedChangeTag: changeTag)
                )
            } else {
                mutation = try CloudRecordMutation(
                    id: id,
                    modelID: client.modelID,
                    values: client.fields,
                    policy: .insert
                )
            }
            try stage(mutation)
            conflicts.removeValue(forKey: id)
        case let .apply(mutation):
            guard mutation.id == id else {
                throw CloudContextError.recordBelongsToAnotherModel(
                    id,
                    expected: mutation.modelID,
                    actual: conflict.client.modelID
                )
            }
            stagedMutations.removeValue(forKey: id)
            stagedDeletes.remove(id)
            try stage(mutation)
            conflicts.removeValue(forKey: id)
        }
    }
}

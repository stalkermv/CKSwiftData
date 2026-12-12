import Foundation

extension CloudModelContext {
    func reconcileCapturedEdits(
        _ edits: [CapturedModelEdit],
        against snapshots: [CloudRecordSnapshot]
    ) -> [CapturedModelEdit] {
        edits.compactMap { edit in
            let state = recordContext.state(for: edit.id)
            guard state != .deleted, state != .detached else {
                // A local delete/detach that wins while the request is in
                // flight supersedes any older direct setter. Do not attempt
                // to re-stage that stale edit after the fetch completes.
                return nil
            }
            guard let pageSnapshot = snapshots.first(where: { $0.id == edit.id }) else {
                return edit
            }
            let server = recordContext.snapshot(for: edit.id) ?? pageSnapshot
            guard server.isPartial == false else { return edit }
            if state == .dirty {
                // A dirty partial baseline already has a pending mutation.
                // Keep the newer direct value even when it happens to equal
                // the full server field; otherwise materialization would
                // replay the older pending value over the user's latest one.
                return edit
            }
            let values = edit.values.filter { fieldID, value in
                server.fields[fieldID] != value
            }
            let removedFields = Set(edit.removedFields.filter {
                server.fields[$0] != nil
            })
            guard values.isEmpty == false || removedFields.isEmpty == false else {
                return nil
            }
            return CapturedModelEdit(
                id: edit.id,
                modelID: edit.modelID,
                values: values,
                removedFields: removedFields
            )
        }
    }

    func rebaseCapturedEdits(
        _ edits: [CapturedModelEdit],
        onto snapshots: [CloudRecordSnapshot]
    ) throws {
        for edit in edits {
            let state = recordContext.state(for: edit.id)
            guard state != .deleted, state != .detached else { continue }
            guard let pageSnapshot = snapshots.first(where: { $0.id == edit.id }) else { continue }
            let server = recordContext.snapshot(for: edit.id) ?? pageSnapshot
            let policy: CloudRecordWritePolicy = if recordContext.state(for: edit.id) == .dirty,
                                                    recordContext.baseline(for: edit.id)?.isPartial == false,
                                                    let pending = recordContext.pendingMutation(for: edit.id)
            {
                // A full fetch must retain the original optimistic policy for
                // an already-dirty record. Replaying a direct setter should
                // not turn a potential server conflict into an implicit
                // last-writer-wins update.
                pending.policy
            } else if let changeTag = server.changeTag {
                .update(expectedChangeTag: changeTag)
            } else {
                .upsert
            }
            try recordContext.stage(
                CloudRecordMutation(
                    id: edit.id,
                    modelID: edit.modelID,
                    values: edit.values,
                    removedFields: edit.removedFields,
                    policy: policy
                )
            )
        }
    }

    func reapplyCapturedEdits(
        _ edits: [CapturedModelEdit],
        onto snapshots: [CloudRecordSnapshot]
    ) throws {
        for edit in edits {
            let state = recordContext.state(for: edit.id)
            guard state != .deleted, state != .detached else { continue }
            guard let pageSnapshot = snapshots.first(where: { $0.id == edit.id }) else { continue }
            let server = recordContext.snapshot(for: edit.id) ?? pageSnapshot
            guard server.isPartial == false,
                  let model = models[edit.id] else { continue }
            var fields = server.fields
            for (fieldID, value) in edit.values {
                fields[fieldID] = value
            }
            for fieldID in edit.removedFields {
                fields.removeValue(forKey: fieldID)
            }
            try model.applyCloudRecordSnapshot(CloudRecordSnapshot(
                id: server.id,
                modelID: server.modelID,
                changeTag: server.changeTag,
                fields: fields
            ))
        }
    }
}

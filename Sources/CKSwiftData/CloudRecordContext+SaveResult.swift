import Foundation

extension CloudRecordContext {
    func mergeSaveResult(
        _ result: CloudModifyResult,
        capturedRevisions: [CloudRecordIdentifier: UInt64],
        capturedGenerations: [CloudRecordIdentifier: UInt64],
        capturedDiscardEpochs: [CloudRecordIdentifier: UInt64],
        capturedBaselines: [CloudRecordIdentifier: CloudRecordSnapshot],
        capturedSnapshots: [CloudRecordIdentifier: CloudRecordSnapshot]
    ) {
        for snapshot in result.saved {
            let id = snapshot.id
            guard revisions[id] != nil else { continue }
            guard let generation = capturedGenerations[id],
                  (discardBarrierEpochs[id] ?? 0) <= (capturedDiscardEpochs[id] ?? 0),
                  acceptSaveGeneration(for: id, generation: generation)
            else {
                continue
            }
            guard revisions[id] == capturedRevisions[id] else {
                // A low-level caller may stage another mutation while the
                // previous request is in flight. The server result is still
                // the new ancestor, but the pending mutation must be rebased
                // onto its change tag; otherwise an earlier `.insert` or
                // `.update` policy would self-conflict on the next retry.
                // An explicit `detach` removes the revision entirely, so its
                // in-flight result must not resurrect an identity-map entry.
                guard revisions[id] != nil else { continue }
                guard hasNewerAuthoritativeSnapshot(
                    for: id,
                    capturedBaseline: capturedBaselines[id],
                    capturedSnapshot: capturedSnapshots[id],
                    matching: snapshot
                ) == false else { continue }
                baselines[id] = snapshot
                if let pending = stagedMutations[id] {
                    stagedMutations[id] = rebased(
                        pending,
                        onto: snapshot
                    )
                    if let current = snapshots[id] {
                        snapshots[id] = validated {
                            try CloudRecordSnapshot(
                                id: current.id,
                                modelID: current.modelID,
                                changeTag: snapshot.changeTag,
                                fields: current.fields,
                                isPartial: current.isPartial
                            )
                        } ?? current
                    }
                    states[id] = .dirty
                } else {
                    // Rollback/discard can finish while an insert or update
                    // is already committed remotely. The response cannot be
                    // undone; promote it to the current local baseline so a
                    // bound model remains tracked instead of becoming a
                    // detached, silent no-op on its next edit. Preserve a
                    // newer local delete intent when one is staged.
                    snapshots[id] = snapshot
                    states[id] = stagedDeletes.contains(id) ? .deleted : .clean
                    failures.removeValue(forKey: id)
                    conflicts.removeValue(forKey: id)
                }
                latestCommittedSaveGenerations[id] = generation
                continue
            }
            snapshots[id] = snapshot
            baselines[id] = snapshot
            states[id] = .clean
            stagedMutations.removeValue(forKey: id)
            stagedDeletes.remove(id)
            failures.removeValue(forKey: id)
            conflicts.removeValue(forKey: id)
            latestCommittedSaveGenerations[id] = generation
        }

        for id in result.deleted {
            guard revisions[id] != nil else { continue }
            guard let generation = capturedGenerations[id],
                  (discardBarrierEpochs[id] ?? 0) <= (capturedDiscardEpochs[id] ?? 0),
                  acceptSaveGeneration(for: id, generation: generation)
            else {
                continue
            }
            guard revisions[id] == capturedRevisions[id] ||
                (stagedMutations[id] == nil &&
                    hasNewerAuthoritativeSnapshot(
                        for: id,
                        capturedBaseline: capturedBaselines[id],
                        capturedSnapshot: capturedSnapshots[id]
                    ) == false) else { continue }
            snapshots.removeValue(forKey: id)
            baselines.removeValue(forKey: id)
            stagedMutations.removeValue(forKey: id)
            stagedDeletes.remove(id)
            states[id] = .deleted
            failures.removeValue(forKey: id)
            conflicts.removeValue(forKey: id)
            latestCommittedSaveGenerations[id] = generation
        }

        for failure in result.failures {
            guard revisions[failure.id] != nil else { continue }
            guard let generation = capturedGenerations[failure.id],
                  (discardBarrierEpochs[failure.id] ?? 0) <= (capturedDiscardEpochs[failure.id] ?? 0),
                  revisions[failure.id] == capturedRevisions[failure.id],
                  acceptSaveGeneration(for: failure.id, generation: generation)
            else {
                continue
            }
            failures[failure.id] = failure.error
            if let conflict = failure.conflict {
                let client = snapshots[failure.id] ?? conflict.client
                conflicts[failure.id] = conflict
                    .with(client: client, ancestor: baselines[failure.id])
            } else if case .conflict = failure.error,
                      let client = snapshots[failure.id]
            {
                conflicts[failure.id] = CloudRecordConflict(
                    id: failure.id,
                    ancestor: baselines[failure.id],
                    client: client
                )
            }
            if states[failure.id] != .deleted {
                states[failure.id] = snapshots[failure.id] == nil ? .inserted : .dirty
            }
        }
    }

    private func hasNewerAuthoritativeSnapshot(
        for id: CloudRecordIdentifier,
        capturedBaseline: CloudRecordSnapshot?,
        capturedSnapshot: CloudRecordSnapshot?,
        matching candidate: CloudRecordSnapshot? = nil
    ) -> Bool {
        guard let current = baselines[id] else { return false }
        if let candidate, sameAuthoritativeVersion(current, candidate) {
            return false
        }
        let captured = capturedBaseline ?? capturedSnapshot
        guard let captured else { return false }

        // A projection changes the shape of a snapshot without changing the
        // CloudKit version. Compare change tags first so an old projected
        // response with the same tag cannot suppress an in-flight save.
        return sameAuthoritativeVersion(current, captured) == false
    }

    private func sameAuthoritativeVersion(
        _ lhs: CloudRecordSnapshot,
        _ rhs: CloudRecordSnapshot
    ) -> Bool {
        if let currentTag = lhs.changeTag,
           let capturedTag = rhs.changeTag
        {
            return currentTag == capturedTag
        }
        if lhs.changeTag != rhs.changeTag {
            return false
        }

        // Untagged records are normally inserts. When both sides are complete
        // snapshots, their fields are the only remaining authoritative
        // identity. Ignore projection shape and fields when either side is
        // partial because omitted values cannot establish a newer version.
        guard lhs.isPartial == false, rhs.isPartial == false else {
            return false
        }
        return lhs.fields == rhs.fields
    }

    func rebased(
        _ mutation: CloudRecordMutation,
        onto snapshot: CloudRecordSnapshot
    ) -> CloudRecordMutation {
        let policy: CloudRecordWritePolicy = switch mutation.policy {
        case .insert, .update:
            if let changeTag = snapshot.changeTag {
                .update(expectedChangeTag: changeTag)
            } else {
                .upsert
            }
        case .upsert:
            .upsert
        }
        return validated {
            try CloudRecordMutation(
                id: mutation.id,
                modelID: mutation.modelID,
                values: mutation.values,
                removedFields: mutation.removedFields,
                policy: policy
            )
        } ?? mutation
    }
}

import Foundation

extension CloudRecordContext {
    @discardableResult
    func mergeFetched(_ snapshot: CloudRecordSnapshot) -> Bool {
        guard let currentState = states[snapshot.id] else {
            snapshots[snapshot.id] = snapshot
            baselines[snapshot.id] = snapshot
            states[snapshot.id] = .clean
            failures.removeValue(forKey: snapshot.id)
            conflicts.removeValue(forKey: snapshot.id)
            return true
        }

        if currentState == .detached {
            // A discard refresh can detach an inserted or deleted local
            // record that had no server baseline. If the page contains a
            // remote record with the same identifier, treat it as a fresh
            // attachment instead of silently returning a stale local object.
            snapshots[snapshot.id] = snapshot
            baselines[snapshot.id] = snapshot
            states[snapshot.id] = .clean
            failures.removeValue(forKey: snapshot.id)
            conflicts.removeValue(forKey: snapshot.id)
            return true
        }

        guard currentState == .clean else {
            guard currentState == .dirty,
                  snapshot.isPartial == false,
                  baselines[snapshot.id]?.isPartial == true,
                  let pending = stagedMutations[snapshot.id] else { return false }
            // A full fetch can arrive after a partial fetch has already
            // staged a local field edit. Promote the full server record to the
            // new ancestor, then replay only the pending mutation over it and
            // rebase its change-tag policy. This lets typed materialization
            // observe remote changes in untouched fields without losing the
            // local edit.
            var fields = snapshot.fields
            for fieldID in pending.removedFields {
                fields.removeValue(forKey: fieldID)
            }
            for (fieldID, value) in pending.values {
                fields[fieldID] = value
            }
            if let merged = validated({
                try CloudRecordSnapshot(
                    id: snapshot.id,
                    modelID: snapshot.modelID,
                    changeTag: snapshot.changeTag,
                    fields: fields,
                    isPartial: false
                )
            }) {
                baselines[snapshot.id] = snapshot
                snapshots[snapshot.id] = merged
                stagedMutations[snapshot.id] = rebased(pending, onto: snapshot)
                failures.removeValue(forKey: snapshot.id)
                conflicts.removeValue(forKey: snapshot.id)
                return true
            }
            return false
        }
        if snapshot.isPartial {
            // A projected CloudKit record carries the current change tag but
            // intentionally omits every field outside desiredFields. Merge
            // its known values into the identity map, while retaining the
            // partial marker so a typed full-model save cannot mistake stale
            // omitted values for a complete server baseline.
            let current = snapshots[snapshot.id]
            let baseline = baselines[snapshot.id] ?? current
            snapshots[snapshot.id] = mergedPartialSnapshot(snapshot, onto: current)
            baselines[snapshot.id] = mergedPartialSnapshot(snapshot, onto: baseline)
        } else {
            snapshots[snapshot.id] = snapshot
            baselines[snapshot.id] = snapshot
        }
        failures.removeValue(forKey: snapshot.id)
        conflicts.removeValue(forKey: snapshot.id)
        return true
    }

    /// Applies the server result of an explicit discard refresh while retaining
    /// only mutations created after that refresh began. A revision change alone
    /// is too coarse here: an overlapping typed fetch can stage a newer field
    /// edit alongside an older pending mutation that the discard must remove.
    func mergeDiscardedFetched(
        _ snapshot: CloudRecordSnapshot,
        startingMutation: CloudRecordMutation?,
        hadStartingDelete: Bool
    ) throws {
        let currentMutation = stagedMutations[snapshot.id]
        let postDiscardMutation = mutationDelta(
            from: startingMutation,
            to: currentMutation
        )
        let postDiscardDelete = stagedDeletes.contains(snapshot.id) && !hadStartingDelete

        discardChanges(for: snapshot.id)
        mergeFetched(snapshot)

        if postDiscardDelete {
            try delete(snapshot.id)
        } else if let postDiscardMutation {
            let values = postDiscardMutation.values.filter { fieldID, value in
                snapshot.fields[fieldID] != value
            }
            let removedFields = postDiscardMutation.removedFields.filter {
                snapshot.fields[$0] != nil
            }
            guard values.isEmpty == false || removedFields.isEmpty == false else {
                return
            }
            let policy: CloudRecordWritePolicy = if let changeTag = snapshot.changeTag {
                .update(expectedChangeTag: changeTag)
            } else {
                .upsert
            }
            try stage(CloudRecordMutation(
                id: snapshot.id,
                modelID: postDiscardMutation.modelID,
                values: values,
                removedFields: removedFields,
                policy: policy
            ))
        }
    }

    private func mutationDelta(
        from starting: CloudRecordMutation?,
        to current: CloudRecordMutation?
    ) -> CloudRecordMutation? {
        guard let current else { return nil }
        var fieldIDs = Set<CloudFieldIdentifier>()
        if let starting {
            fieldIDs.formUnion(starting.values.keys)
            fieldIDs.formUnion(starting.removedFields)
        }
        fieldIDs.formUnion(current.values.keys)
        fieldIDs.formUnion(current.removedFields)
        var values = [CloudFieldIdentifier: CloudRecordValue]()
        var removedFields = Set<CloudFieldIdentifier>()
        for fieldID in fieldIDs {
            let startingState = mutationFieldState(starting, fieldID: fieldID)
            let currentState = mutationFieldState(current, fieldID: fieldID)
            guard startingState != currentState else { continue }
            switch currentState {
            case let .value(value): values[fieldID] = value
            case .removed: removedFields.insert(fieldID)
            case .absent: break
            }
        }
        guard values.isEmpty == false || removedFields.isEmpty == false else { return nil }
        return validated {
            try CloudRecordMutation(
                id: current.id,
                modelID: current.modelID,
                values: values,
                removedFields: removedFields,
                policy: current.policy
            )
        }
    }

    private enum MutationFieldState: Equatable {
        case absent
        case value(CloudRecordValue)
        case removed
    }

    private func mutationFieldState(
        _ mutation: CloudRecordMutation?,
        fieldID: CloudFieldIdentifier
    ) -> MutationFieldState {
        guard let mutation else { return .absent }
        if let value = mutation.values[fieldID] { return .value(value) }
        if mutation.removedFields.contains(fieldID) { return .removed }
        return .absent
    }

    private func mergedPartialSnapshot(
        _ incoming: CloudRecordSnapshot,
        onto existing: CloudRecordSnapshot?
    ) -> CloudRecordSnapshot {
        guard let existing else { return incoming }
        var fields = existing.fields
        fields.merge(incoming.fields) { _, incoming in incoming }
        // All inputs have already passed CloudRecordSnapshot validation. The
        // only throwing condition is an empty change tag, which cannot be
        // produced by a valid incoming snapshot; retain the incoming value as
        // a defensive fallback if a custom implementation violates it.
        return validated {
            try CloudRecordSnapshot(
                id: incoming.id,
                modelID: incoming.modelID,
                changeTag: incoming.changeTag ?? existing.changeTag,
                fields: fields,
                isPartial: true
            )
        } ?? incoming
    }

    func mergeFetchFailures(
        _ failures: [CloudRecordFailure],
        generation: UInt64,
        startingRevisions: [CloudRecordIdentifier: UInt64],
        startingStates: [CloudRecordIdentifier: CloudModelState]
    ) {
        for failure in failures {
            let revisionAtStart = startingRevisions[failure.id] ?? 0
            let revisionNow = revisions[failure.id] ?? 0
            let stateAtStart = startingStates[failure.id] ?? .detached
            let stateNow = states[failure.id] ?? .detached
            guard revisionAtStart == revisionNow,
                  stateAtStart == stateNow,
                  acceptFetchGeneration(for: failure.id, generation: generation)
            else {
                continue
            }
            self.failures[failure.id] = failure.error
            if let conflict = failure.conflict {
                conflicts[failure.id] = conflict
            }
        }
    }

    func merge(
        _ incoming: CloudRecordMutation,
        with previous: CloudRecordMutation?
    ) throws -> CloudRecordMutation {
        guard let previous else { return incoming }
        guard previous.modelID == incoming.modelID else {
            throw CloudContextError.recordBelongsToAnotherModel(
                incoming.id,
                expected: incoming.modelID,
                actual: previous.modelID
            )
        }

        var values = previous.values
        var removed = previous.removedFields
        for field in incoming.removedFields {
            values.removeValue(forKey: field)
            removed.insert(field)
        }
        for (field, value) in incoming.values {
            removed.remove(field)
            values[field] = value
        }
        let policy: CloudRecordWritePolicy = switch (previous.policy, incoming.policy) {
        case (.insert, _): .insert
        case (_, .insert): .insert
        case let (.update(tag), _): .update(expectedChangeTag: tag)
        case let (_, .update(tag)): .update(expectedChangeTag: tag)
        case (.upsert, .upsert): .upsert
        }
        return try CloudRecordMutation(
            id: incoming.id,
            modelID: incoming.modelID,
            values: values,
            removedFields: removed,
            policy: policy
        )
    }
}

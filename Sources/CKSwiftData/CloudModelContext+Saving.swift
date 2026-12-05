import Foundation

extension CloudModelContext {
    /// Encodes bound model values, stages their field diffs, and persists all
    /// changes. Partial failures remain visible through the returned result and
    /// through `recordContext.lastFailure(for:)`.
    public func save(
        atomic: Bool = true,
        retryPolicy: CloudRetryPolicy = .none
    ) async throws -> CloudModifyResult {
        try await save(
            assets: [:],
            atomic: atomic,
            retryPolicy: retryPolicy
        )
    }

    /// Saves bound models while supplying the staged local files for asset
    /// fields. Asset leases remain owned by the caller and may be cleaned after
    /// this operation returns.
    public func save(
        assets: [CloudAssetMutationKey: CloudAssetUpload],
        atomic: Bool = true,
        retryPolicy: CloudRetryPolicy = .none
    ) async throws -> CloudModifyResult {
        activeSaveCount += 1
        defer {
            activeSaveCount -= 1
            reclaimRollbackMetadataIfPossible()
        }
        let rollbackGenerationsAtSaveStart = rollbackGenerations
        // Keep a before-request projection for every bound model, including a
        // model already marked for deletion. A rollback can restore that
        // model while the delete is in flight, and a direct setter made after
        // the rollback must be treated as an explicit recreation rather than
        // being silently removed when the successful delete response arrives.
        // This method is main-actor isolated and has not suspended yet, so the
        // same typed snapshots can feed staging without a second bridge pass.
        let snapshotsAtSaveStart: [CloudRecordIdentifier: CloudRecordSnapshot] =
            try Dictionary(uniqueKeysWithValues: models.map { id, model in
                try (id, model.cloudRecordSnapshot(in: zone))
            })
        let fieldsAtSaveStart = snapshotsAtSaveStart.mapValues(\.fields)
        try stageBoundModels(
            assets: assets,
            snapshotsAtSaveStart: snapshotsAtSaveStart
        )
        // Capture the exact model fields that entered the async request. A
        // bound model can still be edited by another main-actor callback while
        // CloudKit is in flight; direct property setters do not touch the
        // record-context revision counter. The post-save comparison below
        // preserves such an edit instead of applying the older server echo on
        // top of it.
        let fieldsSentByModel: [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]] =
            Dictionary(uniqueKeysWithValues: snapshotsAtSaveStart.compactMap { id, snapshot in
                guard recordContext.state(for: id) == .inserted ||
                    recordContext.state(for: id) == .dirty else { return nil }
                return (id, snapshot.fields)
            })
        let result = try await recordContext.save(
            assets: assets,
            atomic: atomic,
            retryPolicy: retryPolicy
        )
        var changedDuringSave = Set<CloudRecordIdentifier>()
        var currentSnapshotsByID = [CloudRecordIdentifier: CloudRecordSnapshot]()
        for snapshot in result.saved {
            guard let model = models[snapshot.id],
                  let sentFields = fieldsSentByModel[snapshot.id] else { continue }
            let current = try model.cloudRecordSnapshot(in: zone)
            currentSnapshotsByID[snapshot.id] = current
            if current.fields != sentFields {
                changedDuringSave.insert(snapshot.id)
            }
        }
        for snapshot in result.saved {
            guard let model = models[snapshot.id] else { continue }
            guard changedDuringSave.contains(snapshot.id) == false else { continue }
            let authoritative = recordContext.snapshot(for: snapshot.id)
            try model.applyCloudRecordSnapshot(authoritative ?? snapshot)
        }
        // Re-stage a direct edit that happened while the request was in
        // flight. The successful server snapshot is now the new ancestor, so
        // the next save uses its change tag and cannot be lost or overwritten.
        for id in changedDuringSave {
            guard let returned = result.saved.first(where: { $0.id == id }),
                  let current = currentSnapshotsByID[id] else { continue }
            // A newer typed save may already have committed the current model
            // fields while this request was in flight. Do not restage those
            // fields against the older raw response; the identity map is the
            // authoritative generation-filtered outcome.
            let server = recordContext.snapshot(for: id) ?? returned
            if server.fields == current.fields {
                continue
            }
            let removedFields = Set(server.fields.keys).subtracting(current.fields.keys)
            let policy: CloudRecordWritePolicy = if let changeTag = server.changeTag {
                .update(expectedChangeTag: changeTag)
            } else {
                .upsert
            }
            try recordContext.stage(
                CloudRecordMutation(
                    id: id,
                    modelID: current.modelID,
                    values: current.fields,
                    removedFields: removedFields,
                    policy: policy
                )
            )
        }
        for id in result.deleted {
            guard recordContext.state(for: id) == .deleted,
                  recordContext.snapshot(for: id) == nil else { continue }
            if let model = models[id],
               let fieldsAtStart = fieldsAtSaveStart[id]
            {
                let current = try model.cloudRecordSnapshot(in: zone)
                let rollbackGenerationChanged = (rollbackGenerations[id] ?? 0) >
                    (rollbackGenerationsAtSaveStart[id] ?? 0)
                let comparisonFields = rollbackGenerationChanged
                    ? rollbackRestoredFields[id]
                    : fieldsAtStart
                if current.fields != (comparisonFields ?? fieldsAtStart) {
                    // The remote delete won, but the user edited the bound
                    // model after rollback restored its baseline. Re-enter
                    // the identity map as a strict insert so a concurrent
                    // recreation produces an explicit conflict instead of a
                    // silent overwrite. Comparing with the rollback snapshot
                    // avoids treating a pre-delete edit that rollback erased
                    // as a new edit.
                    recordContext.discardChanges(for: id)
                    try recordContext.stage(CloudRecordMutation(
                        id: id,
                        modelID: current.modelID,
                        values: current.fields,
                        policy: .insert
                    ))
                    continue
                }
            }
            models.removeValue(forKey: id)
        }
        return result
    }

    private func stageBoundModels(
        assets: [CloudAssetMutationKey: CloudAssetUpload] = [:],
        snapshotsAtSaveStart: [CloudRecordIdentifier: CloudRecordSnapshot]
    ) throws {
        for (id, model) in models {
            let state = recordContext.state(for: id)
            guard state == .inserted || state == .dirty || state == .clean else { continue }
            let snapshot = try snapshotsAtSaveStart[id] ?? model.cloudRecordSnapshot(in: zone)
            guard snapshot.id == id else {
                throw CloudModelRuntimeError.invalidSnapshot(
                    id,
                    reason: "a bound model changed its record identifier"
                )
            }
            var values = snapshot.fields
            // The generated legacy backing layer may expose an asset through a
            // temporary CKAsset path whose filename is not the managed stager's
            // reference ID. The explicit field binding is authoritative for a
            // typed save, so replace only the bound asset fields before the
            // mutation reaches the CloudKit adapter.
            for (key, upload) in assets where key.recordID == id {
                values[key.fieldID] = .asset(upload.reference)
            }
            let baseline = recordContext.baseline(for: id)
            let current = recordContext.snapshot(for: id)
            let baselineFields = baseline.map { Set($0.fields.keys) } ?? []
            let currentFields = current.map { Set($0.fields.keys) } ?? []
            let candidateFields = baselineFields.union(currentFields)
            let removedFields = candidateFields.filter {
                values[$0] == nil
            }
            let policy: CloudRecordWritePolicy
            switch state {
            case .inserted:
                policy = .insert
            case .dirty, .clean:
                let hasChanges = values != (current?.fields ?? [:]) || removedFields.isEmpty == false
                if hasChanges, baseline?.isPartial == true {
                    throw CloudContextError.partialSnapshotRequiresFullFetch(id)
                }
                guard let baseline, baseline.changeTag != nil else {
                    if hasChanges == false { continue }
                    policy = .upsert
                    break
                }
                if hasChanges == false { continue }
                policy = .update(expectedChangeTag: baseline.changeTag ?? "")
            case .detached, .deleted:
                continue
            }
            var mutationValues = values
            if case .update = policy {
                // An update sends only what changed. Resending an untouched
                // remote asset would require a fresh upload for it, and the
                // server keeps every field that is not mentioned.
                let uploaded = Set(
                    assets.keys.filter { $0.recordID == id }.map(\.fieldID)
                )
                let currentFields = current?.fields ?? [:]
                mutationValues = values.filter {
                    uploaded.contains($0.key) || currentFields[$0.key] != $0.value
                }
            }
            try recordContext.stage(
                CloudRecordMutation(
                    id: id,
                    modelID: snapshot.modelID,
                    values: mutationValues,
                    removedFields: removedFields,
                    policy: policy
                )
            )
        }
    }
}

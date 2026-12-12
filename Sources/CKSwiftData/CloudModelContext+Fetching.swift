import Foundation

extension CloudModelContext {
    public func fetch<Model: CloudPersistentModel>(
        _ descriptor: CloudFetchDescriptor<Model>,
        retryPolicy: CloudRetryPolicy = .none
    ) async throws -> CloudModelPage<Model> {
        let startCapture = try captureFetchStartState()
        let page = try await recordContext.fetch(
            descriptor.request,
            retryPolicy: retryPolicy
        )
        let editsMadeInFlight = try captureDirectModelEditsMadeSince(
            startCapture.fields,
            includingDirtyModels: true
        )
        let capturedEdits = reconcileCapturedEdits(
            startCapture.edits.merging(editsMadeInFlight),
            against: page.snapshots
        )
        let models = try materialize(
            page.snapshots,
            as: Model.self,
            preservingLocalIDs: Set(capturedEdits.map(\.id))
        )
        try reapplyCapturedEdits(capturedEdits, onto: page.snapshots)
        try rebaseCapturedEdits(capturedEdits, onto: page.snapshots)
        return CloudModelPage(
            models: models,
            nextCursor: page.nextCursor,
            failures: page.failures
        )
    }

    public func refresh<Model: CloudPersistentModel>(
        _ descriptor: CloudFetchDescriptor<Model>,
        discardLocalChanges: Bool = false,
        retryPolicy: CloudRetryPolicy = .none
    ) async throws -> CloudModelPage<Model> {
        if discardLocalChanges,
           descriptor.request.desiredFields.isEmpty == false
        {
            throw CloudContextError.partialRefreshRequiresFullFetch(
                descriptor.request.modelID
            )
        }
        let startingModelFields = try captureModelFieldsForFetch()
        let editsAtStart = discardLocalChanges
            ? []
            : try captureDirectModelEditsRelativeToCurrentSnapshots()
        let inFlightModelFields: [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]] =
            discardLocalChanges ? try captureModelFields() : [:]
        let page = try await recordContext.refresh(
            descriptor.request,
            discardLocalChanges: discardLocalChanges,
            retryPolicy: retryPolicy
        )
        let edits = try reconcileCapturedEdits(
            discardLocalChanges
                ? captureDirectModelEditsMadeSince(
                    inFlightModelFields,
                    includingDirtyModels: true
                )
                : editsAtStart.merging(
                    captureDirectModelEditsMadeSince(
                        startingModelFields,
                        includingDirtyModels: true
                    )
                ),
            against: page.snapshots
        )
        let models = try materialize(
            page.snapshots,
            as: Model.self,
            preservingLocalIDs: Set(edits.map(\.id))
        )
        try reapplyCapturedEdits(edits, onto: page.snapshots)
        try rebaseCapturedEdits(edits, onto: page.snapshots)
        return CloudModelPage(
            models: models,
            nextCursor: page.nextCursor,
            failures: page.failures
        )
    }

    private func materialize<Model: CloudPersistentModel>(
        _ snapshots: [CloudRecordSnapshot],
        as modelType: Model.Type,
        preservingLocalIDs: Set<CloudRecordIdentifier> = []
    ) throws -> [Model] {
        var result = [Model]()
        result.reserveCapacity(snapshots.count)
        for snapshot in snapshots {
            let materializedSnapshot = recordContext.snapshot(for: snapshot.id) ?? snapshot
            let model: Model
            if let existing = models[snapshot.id] {
                guard let typed = existing as? Model else {
                    throw try CloudModelRuntimeError.modelIdentifierMismatch(
                        expected: Model.cloudModelIdentifier(),
                        actual: snapshot.modelID
                    )
                }
                model = typed
                let state = recordContext.state(for: materializedSnapshot.id)
                if state == .clean,
                   preservingLocalIDs.contains(materializedSnapshot.id) == false
                {
                    try model.applyCloudRecordSnapshot(materializedSnapshot)
                } else if state == .dirty,
                          materializedSnapshot.isPartial == false,
                          let merged = recordContext.snapshot(for: materializedSnapshot.id),
                          merged.isPartial == false
                {
                    try model.applyCloudRecordSnapshot(merged)
                }
            } else {
                model = try Model.makeCloudModel(from: materializedSnapshot, in: zone)
                models[materializedSnapshot.id] = model
            }
            result.append(model)
        }
        return result
    }
}

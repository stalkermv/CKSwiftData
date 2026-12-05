import Foundation

/// The typed main-actor facade over `CloudRecordContext`.
@MainActor
public final class CloudModelContext {
    public let recordContext: CloudRecordContext
    public let zone: CloudZoneIdentifier

    var models: [CloudRecordIdentifier: any CloudPersistentModel] = [:]
    var rollbackGenerations: [CloudRecordIdentifier: UInt64] = [:]
    private var nextRollbackGeneration: UInt64 = 0
    var rollbackRestoredFields: [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]] = [:]
    var activeSaveCount = 0

    public init(recordContext: CloudRecordContext, zone: CloudZoneIdentifier) {
        self.recordContext = recordContext
        self.zone = zone
    }

    public func insert<Model: CloudPersistentModel>(_ model: Model) throws {
        let id = try model.cloudRecordIdentifier(in: zone)
        let snapshot = try model.cloudRecordSnapshot(in: zone)
        guard snapshot.id == id else {
            throw CloudModelRuntimeError.invalidSnapshot(
                id,
                reason: "the model returned a different record identifier"
            )
        }
        try recordContext.insert(snapshot)
        models[id] = model
    }

    public func delete<Model: CloudPersistentModel>(_ model: Model) throws {
        let id = try model.cloudRecordIdentifier(in: zone)
        try recordContext.delete(id)
        if recordContext.state(for: id) == .detached {
            models.removeValue(forKey: id)
        }
    }

    /// Rolls back all local changes and reapplies the last server baselines to
    /// currently materialized models.
    public func rollback() throws {
        defer { reclaimRollbackMetadataIfPossible() }
        let ids = Array(models.keys)
        for id in ids {
            recordContext.discardChanges(for: id)
            guard let model = models[id], let baseline = recordContext.baseline(for: id) else {
                nextRollbackGeneration &+= 1
                rollbackGenerations[id] = nextRollbackGeneration
                rollbackRestoredFields.removeValue(forKey: id)
                continue
            }
            try model.applyCloudRecordSnapshot(baseline)
            nextRollbackGeneration &+= 1
            rollbackGenerations[id] = nextRollbackGeneration
            rollbackRestoredFields[id] = baseline.fields
        }
    }

    public func state<Model: CloudPersistentModel>(for model: Model) throws -> CloudModelState {
        try recordContext.state(for: model.cloudRecordIdentifier(in: zone))
    }

    public func snapshot<Model: CloudPersistentModel>(
        for model: Model
    ) throws -> CloudRecordSnapshot? {
        try recordContext.snapshot(for: model.cloudRecordIdentifier(in: zone))
    }

    public func conflict<Model: CloudPersistentModel>(
        for model: Model
    ) throws -> CloudConflict<Model>? {
        let id = try model.cloudRecordIdentifier(in: zone)
        guard let conflict = recordContext.conflict(for: id) else { return nil }
        return CloudConflict(model: model, record: conflict)
    }

    public func resolveConflict<Model: CloudPersistentModel>(
        for model: Model,
        using resolution: CloudConflictResolution
    ) throws {
        let id = try model.cloudRecordIdentifier(in: zone)
        try recordContext.resolveConflict(for: id, using: resolution)
        if case .useServer = resolution {
            if let server = recordContext.snapshot(for: id) {
                try model.applyCloudRecordSnapshot(server)
            } else {
                // The server no longer has the record and the caller accepted
                // that deletion. Unbind the model exactly as a completed
                // delete does, so the context no longer reports it as a
                // tracked model whose edits a later save would persist.
                models.removeValue(forKey: id)
            }
        } else if case .apply = resolution,
                  let current = recordContext.snapshot(for: id)
        {
            try model.applyCloudRecordSnapshot(current)
        }
    }

    func reclaimRollbackMetadataIfPossible() {
        guard activeSaveCount == 0 else { return }
        // Rollback metadata is only needed to compare a rollback that occurs
        // while a typed save is in flight. Once the last save has finished,
        // the next save captures the current model fields as its own baseline
        // and does not need historical generations or field dictionaries.
        rollbackGenerations.removeAll(keepingCapacity: false)
        rollbackRestoredFields.removeAll(keepingCapacity: false)
    }
}

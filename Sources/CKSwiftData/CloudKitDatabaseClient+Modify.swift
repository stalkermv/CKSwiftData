import CloudKit
import Foundation

extension CloudKitDatabaseClient {
    public func modify(
        saving mutations: [CloudRecordMutation],
        deleting recordIDs: [CloudRecordIdentifier],
        atomic: Bool
    ) async throws -> CloudModifyResult {
        try await modify(
            saving: mutations,
            deleting: recordIDs,
            assets: [:],
            atomic: atomic
        )
    }

    /// Uploads staged local assets together with their record mutations. The
    /// caller owns the leases and may clean them after this operation returns.
    public func modify(
        saving mutations: [CloudRecordMutation],
        deleting recordIDs: [CloudRecordIdentifier],
        assets: [CloudAssetMutationKey: CloudAssetUpload],
        atomic: Bool
    ) async throws -> CloudModifyResult {
        guard mutations.isEmpty == false || recordIDs.isEmpty == false else {
            return try CloudModifyResult()
        }
        let configuredZone = try configuration.recordZoneIdentifier()
        for mutation in mutations where mutation.id.zone != configuredZone {
            throw CloudKitDatabaseClientError.invalidZone(mutation.id.zone)
        }
        for id in recordIDs where id.zone != configuredZone {
            throw CloudKitDatabaseClientError.invalidZone(id.zone)
        }
        let effectiveAtomic = atomic && configuration.supportsAtomicWrites
        var records = [CKRecord]()
        var failures = [CloudRecordFailure]()
        var atomicPreflightConflict = false

        for mutation in mutations {
            do {
                let model = try model(for: mutation.modelID)
                let record = try await prepareRecord(
                    for: mutation,
                    model: model,
                    assets: assets
                )
                records.append(record)
            } catch let conflict as CloudKitPreflightConflict {
                let error = CloudModelError.conflict(
                    conflict.id,
                    expectedChangeTag: conflict.expectedChangeTag,
                    actualChangeTag: conflict.actualChangeTag
                )
                if effectiveAtomic { atomicPreflightConflict = true }
                var clientFields = conflict.server.fields
                for fieldID in mutation.removedFields {
                    clientFields.removeValue(forKey: fieldID)
                }
                for (fieldID, value) in mutation.values {
                    clientFields[fieldID] = value
                }
                let client = try? CloudRecordSnapshot(
                    id: mutation.id,
                    modelID: mutation.modelID,
                    changeTag: conflict.expectedChangeTag,
                    fields: clientFields
                )
                failures.append(CloudRecordFailure(
                    id: mutation.id,
                    operation: .save,
                    error: error,
                    conflict: client.map {
                        CloudRecordConflict(
                            id: mutation.id,
                            client: $0,
                            server: conflict.server
                        )
                    }
                ))
            } catch {
                let error = error as? CloudModelError ?? map(error: error, id: mutation.id)
                if effectiveAtomic { throw error }
                failures.append(CloudRecordFailure(
                    id: mutation.id,
                    operation: .save,
                    error: error
                ))
            }
        }

        if effectiveAtomic, atomicPreflightConflict {
            return try CloudModifyResult(failures: failures)
        }

        let deleteIDs = try recordIDs.map(cloudRecordID(from:))
        if records.isEmpty, deleteIDs.isEmpty {
            return try CloudModifyResult(failures: failures)
        }
        let result: (
            saveResults: [CKRecord.ID: Result<CKRecord, any Error>],
            deleteResults: [CKRecord.ID: Result<Void, any Error>]
        )
        do {
            result = try await database.modifyRecords(
                saving: records,
                deleting: deleteIDs,
                savePolicy: .ifServerRecordUnchanged,
                atomically: effectiveAtomic
            )
        } catch is CancellationError {
            throw CloudModelError.cancelled
        } catch {
            throw map(error: error)
        }

        var saved = [CloudRecordSnapshot]()
        for record in records {
            guard let outcome = result.saveResults[record.recordID] else { continue }
            let id = try cloudRecordIdentifier(from: record.recordID)
            switch outcome {
            case let .success(savedRecord):
                guard let mutation = mutations.first(where: { $0.id == id }) else {
                    throw CloudModelError.invalidRequest("missing prepared model")
                }
                let model = try model(for: mutation.modelID)
                try saved.append(snapshot(from: savedRecord, model: model))
            case let .failure(error):
                let mutation = mutations.first { $0.id == id }
                let modelID = mutation?.modelID
                let mapped = map(error: error, id: id)
                failures.append(CloudRecordFailure(
                    id: id,
                    operation: .save,
                    error: mapped,
                    conflict: conflict(
                        from: error,
                        id: id,
                        modelID: modelID,
                        clientRecord: record
                    )
                ))
            }
        }

        var deleted = [CloudRecordIdentifier]()
        for id in recordIDs {
            let ckID = try cloudRecordID(from: id)
            guard let outcome = result.deleteResults[ckID] else { continue }
            switch outcome {
            case .success:
                deleted.append(id)
            case let .failure(error):
                failures.append(CloudRecordFailure(
                    id: id,
                    operation: .delete,
                    error: map(error: error, id: id)
                ))
            }
        }
        let hasConflictFailure = failures.contains { failure in
            if failure.conflict != nil { return true }
            if case .conflict = failure.error { return true }
            return false
        }
        if effectiveAtomic,
           failures.isEmpty == false,
           atomicPreflightConflict == false,
           hasConflictFailure == false
        {
            throw failures[0].error
        }
        return try CloudModifyResult(saved: saved, deleted: deleted, failures: failures)
    }
}

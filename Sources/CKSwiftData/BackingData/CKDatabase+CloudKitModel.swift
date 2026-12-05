import CloudKit
import Logging

private extension Logger {
    static let legacy = Logger(label: "CKSwiftData.Legacy")
}

extension CKDatabase {
    public func save<T: CloudKitModel>(_ model: T) async throws -> T {
        guard let backingData = model.persistentBackingData as? CKBackingData<T> else {
            throw CloudModelRuntimeError.missingBackingData
        }
        // Save every related record first, including each member of a
        // to-many relationship, so the parent never references a child that
        // was not saved.
        var savedRelated = [CKRecord.ID: CKRecord]()
        for related in backingData.relatedRecordsToSave {
            savedRelated[related.recordID] = try await save(related)
        }
        backingData.adoptSavedRelatedRecords(savedRelated)

        let savedRecord = try await save(backingData.record)
        backingData.record = savedRecord
        backingData.database = self
        return T(backingData: backingData)
    }

    public func delete<T: CloudKitModel>(_ model: T) async throws {
        guard let backingData = model.persistentBackingData as? CKBackingData<T> else {
            throw CloudModelRuntimeError.missingBackingData
        }
        try await deleteRecord(withID: backingData.recordID)
    }

    public func records<T: CloudKitModel>(
        of type: T.Type,
        matching query: CKQuery,
        inZoneWith zoneID: CKRecordZone.ID? = nil,
        desiredKeys: [CKRecord.FieldKey]? = nil,
        resultsLimit: Int = CKQueryOperation.maximumResults
    ) async throws -> (records: [T], queryCursor: CKQueryOperation.Cursor?) {
        var decoded: [T] = []
        let result = try await records(
            matching: query,
            inZoneWith: zoneID,
            desiredKeys: desiredKeys,
            resultsLimit: resultsLimit
        )

        for (id, matchResult) in result.matchResults {
            switch matchResult {
            case let .success(record):
                let backing = CKBackingData<T>(for: T.self, database: self)
                backing.record = record
                decoded.append(T(backingData: backing))
            case let .failure(error):
                Logger.legacy.error("Failed to fetch a record.", metadata: ["code": "\((error as? CKError)?.code.rawValue ?? -1)"])
                Logger.legacy.debug("Failed to fetch record \(id.recordName): \(error)")
            }
        }
        return (decoded, result.queryCursor)
    }
}

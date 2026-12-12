import CloudKit

extension CKBackingData {
    func loadRelationship<Value>(forKey keyPath: KeyPath<T, Value?>) async throws -> Value?
        where Value: CloudKitModel
    {
        let property = findProperty(forKey: keyPath)

        // If already available via sync path, return it
        if let existing = getValue(forKey: keyPath) { return existing }

        guard let reference = record[property.name] as? CKRecord.Reference,
              let database else { return nil }

        let ids = [reference.recordID]
        let query = CKQuery(recordType: Value.recordType, predicate: NSPredicate(format: "recordID IN %@", ids))
        let (fetched, _) = try await database.records(of: Value.self, matching: query)
        guard let model = fetched.first else { return nil }

        // Update caches
        relatedBackingData[property.name] = model.persistentBackingData
        cachedRelationships[property.name] = .single(AnyCloudKitModel(model))
        return model
    }

    func loadRelationship<Value, OtherModel>(forKey keyPath: KeyPath<T, Value>) async throws -> Value
        where Value: RelationshipCollection, OtherModel == Value.PersistentElement
    {
        let property = findProperty(forKey: keyPath)

        // If already available via sync path or cache, return it
        let current: Value = getValue(forKey: keyPath)
        if (current as? [OtherModel])?.isEmpty == false { return current }

        guard let references = record[property.name] as? [CKRecord.Reference],
              let database, !references.isEmpty
        else {
            return current
        }

        let ids = references.map(\.recordID)
        let query = CKQuery(recordType: OtherModel.recordType, predicate: NSPredicate(format: "recordID IN %@", ids))
        let (fetched, _) = try await database.records(of: OtherModel.self, matching: query)

        // Order according to references
        let mapByName = Dictionary(uniqueKeysWithValues: fetched.map { ($0.recordID.recordName, $0) })
        let ordered: [OtherModel] = references.compactMap { mapByName[$0.recordID.recordName] }

        // Update caches and related backing data snapshot
        var related: [String: Any] = [:]
        for model in ordered {
            related[model.recordID.recordName] = model.persistentBackingData
        }
        relatedBackingData[property.name] = related
        let cached = ordered.map { AnyCloudKitModel($0) }
        cachedRelationships[property.name] = .collection(cached)

        return ordered as? Value ?? (property.defaultValue as? Value ?? preconditionFailureValue(property.name))
    }

    func preloadAllRelationships() async throws {
        guard let database else { return }
        for property in T.schemaMetadata {
            guard let relationship = property.metadata as? Schema.Relationship else { continue }

            if relationship.isToOneRelationship {
                guard relatedBackingData[relationship.name] == nil,
                      let reference = record[relationship.name] as? CKRecord.Reference else { continue }
                let fetched = try await database.record(for: reference.recordID)
                relatedBackingData[relationship.name] = fetched
                continue
            }

            if let references = record[relationship.name] as? [CKRecord.Reference], !references.isEmpty {
                var current = (relatedBackingData[relationship.name] as? [String: Any]) ?? [:]
                let missing = references.map(\.recordID.recordName).filter { current[$0] == nil }
                if missing.isEmpty { continue }

                // Fetch all referenced records and store as CKRecord map
                let ids = references.map(\.recordID)
                let query = CKQuery(recordType: relationship.destination, predicate: NSPredicate(format: "recordID IN %@", ids))
                let result = try await database.records(matching: query)
                for (rid, match) in result.matchResults {
                    if case let .success(rec) = match {
                        current[rid.recordName] = rec
                    }
                }
                relatedBackingData[relationship.name] = current
            }
        }
    }
}

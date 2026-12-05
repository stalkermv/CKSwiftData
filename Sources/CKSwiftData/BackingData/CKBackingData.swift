import CloudKit

/// Record-backed storage used by macro-generated `@CloudModel` declarations.
///
/// This is part of the legacy compatibility layer. New code should use the
/// typed runtime (`CloudModelContainer` and `CloudModelContext`).
final class CKBackingData<T: CloudKitModel>: BackingData {
    typealias Model = T

    var recordID: CKRecord.ID { record.recordID }
    var record: CKRecord
    var relatedBackingData: [String: Any] = [:]
    /// Boundary values that intentionally have no local CKRecord payload yet,
    /// such as a fetched asset reference awaiting explicit materialization.
    var boundaryValues: [String: CloudRecordValue] = [:]
    var cachedRelationships: [String: AnyCachedRelationship] = [:]

    var database: CKDatabase?

    convenience init(for modelType: T.Type) {
        self.init(for: modelType, database: nil)
    }

    init(for modelType: Model.Type, database: CKDatabase? = nil) {
        record = CKRecord(recordType: T.recordType)
        self.database = database
    }

    func findProperty<Value>(forKey keyPath: KeyPath<Model, Value>) -> Schema.PropertyMetadata {
        guard let property = T.schemaMetadata[keyPath] else {
            preconditionFailure("Key path \(keyPath) was not found in the schema metadata of \(T.self)")
        }
        return property
    }

    func clearCachedRelationship(_ name: String) {
        cachedRelationships.removeValue(forKey: name)
    }

    func getValue<Value>(forKey keyPath: KeyPath<T, Value>) -> Value
        where Value: Decodable & CKRecordValueProtocol
    {
        let property = findProperty(forKey: keyPath)
        if let property = property.metadata as? Schema.Attribute, property.options.contains(.externalStorage) {
            if let asset = record[property.name] as? CKAsset,
               let fileURL = asset.fileURL,
               let data = try? Data(contentsOf: fileURL),
               let decodedValue = try? JSONDecoder().decode(Value.self, from: data)
            {
                return decodedValue
            } else {
                return requireValue(property.defaultValue, named: property.name)
            }
        }

        if let value = record.storedValue(
            forKey: property.name,
            encrypted: property.isEncryptedAttribute
        ) as? CKRecordValueProtocol {
            return requireValue(value, named: property.name)
        } else {
            return requireValue(property.defaultValue, named: property.name)
        }
    }

    func getValue<Value>(forKey keyPath: KeyPath<T, Value?>) -> Value? where Value: CKRecordValueProtocol, Value: Decodable {
        let property = findProperty(forKey: keyPath)
        if let value = record.storedValue(
            forKey: property.name,
            encrypted: property.isEncryptedAttribute
        ) as? CKRecordValueProtocol {
            return value as? Value
        } else {
            return nil
        }
    }

    func getValue<Value>(forKey keyPath: KeyPath<T, Value?>) -> Value?
        where Value: CloudKitModel
    {
        let property = findProperty(forKey: keyPath)
        guard record[property.name] as? CKRecord.Reference != nil else {
            return property.defaultValue as? Value
        }

        // Prefer cached relationship if available
        if let cached = cachedRelationships[property.name]?.models(Value.self).first {
            return cached
        }

        // Fallback to related backing data snapshot
        if let backingData = relatedBackingData[property.name] as? CKBackingData<Value> {
            return Value(backingData: backingData)
        } else if let record = relatedBackingData[property.name] as? CKRecord {
            let bd = CKBackingData<Value>(for: Value.self, database: database)
            bd.record = record
            return Value(backingData: bd)
        }

        return nil
    }

    func getValue<Value, OtherModel>(forKey keyPath: KeyPath<T, Value>) -> Value
        where Value: RelationshipCollection, OtherModel == Value.PersistentElement
    {
        let property = findProperty(forKey: keyPath)

        // Prefer the cached collection if it is available. Arrays are kept in
        // declaration/reference order; a Set would make a getter nondeterministic.
        if let cachedModels = cachedRelationships[property.name]?.models(OtherModel.self), !cachedModels.isEmpty {
            return cachedModels as? Value ?? (property.defaultValue as? Value ?? preconditionFailureValue(property.name))
        }

        // Build from related backing data if it matches the record references
        if let references = record[property.name] as? [CKRecord.Reference],
           let stored = relatedBackingData[property.name] as? [String: Any]
        {
            // Preserve order according to references
            let ordered: [OtherModel] = references.compactMap { ref in
                let key = ref.recordID.recordName
                if let bd = stored[key] as? any BackingData<OtherModel> {
                    return OtherModel(backingData: bd)
                } else if let rec = stored[key] as? CKRecord {
                    let bd = CKBackingData<OtherModel>(for: OtherModel.self, database: database)
                    bd.record = rec
                    return OtherModel(backingData: bd)
                } else {
                    return nil
                }
            }
            return ordered as? Value ?? (property.defaultValue as? Value ?? preconditionFailureValue(property.name))
        }

        // No data available → return default value
        return property.defaultValue as? Value ?? preconditionFailureValue(property.name)
    }

    func setValue<Value>(forKey keyPath: KeyPath<T, Value>, to newValue: Value)
        where Value: Encodable & CKRecordValueProtocol
    {
        let property = findProperty(forKey: keyPath)
        if let property = property.metadata as? Schema.Attribute, property.options.contains(.externalStorage) {
            do {
                record[property.name] = try CKAsset(encodable: newValue, fileName: property.name, fileExtension: "data")
            } catch {
                preconditionFailure("Could not stage asset for property '\(property.name)' of \(T.self): \(error)")
            }
        } else {
            record.setStoredValue(
                newValue,
                forKey: property.name,
                encrypted: property.isEncryptedAttribute
            )
        }
        boundaryValues.removeValue(forKey: property.name)
    }

    func setValue<Value>(forKey keyPath: KeyPath<T, Value?>, to newValue: Value?) where Value: CKRecordValueProtocol, Value: Encodable {
        let property = findProperty(forKey: keyPath)
        record.setStoredValue(
            newValue,
            forKey: property.name,
            encrypted: property.isEncryptedAttribute
        )
        boundaryValues.removeValue(forKey: property.name)
    }

    func setValue<Value>(forKey keyPath: KeyPath<T, Value?>, to newValue: Value?)
        where Value: CloudKitModel
    {
        let property = findProperty(forKey: keyPath)
        let relation = property.metadata as? Schema.Relationship
        let stored = storedRelatedModel(relatedBackingData[property.name], as: Value.self)

        if let relation, let stored {
            updateInverseRelationship(for: stored, relation: relation, adding: false)
        }

        if let newValue {
            let reference = CKRecord.Reference(
                recordID: newValue.recordID,
                action: relation?.referenceAction ?? .none
            )

            record[property.name] = reference
            relatedBackingData[property.name] = newValue.persistentBackingData
            boundaryValues.removeValue(forKey: property.name)
            cachedRelationships[property.name] = .single(AnyCloudKitModel(newValue))

            if let relation {
                updateInverseRelationship(for: newValue, relation: relation, adding: true)
            }
        } else {
            record[property.name] = nil
            relatedBackingData.removeValue(forKey: property.name)
            clearCachedRelationship(property.name)
            boundaryValues.removeValue(forKey: property.name)
        }
    }

    func setValue<Value, OtherModel>(forKey keyPath: KeyPath<T, Value>, to newValue: Value)
        where Value: RelationshipCollection, OtherModel == Value.PersistentElement
    {
        let property = findProperty(forKey: keyPath)
        let relation = property.metadata as? Schema.Relationship

        let oldReferences = record[property.name] as? [CKRecord.Reference] ?? []
        let arrayValue = newValue as? [OtherModel] ?? []

        if let relation {
            let newIDs = Set(arrayValue.map(\.recordID))
            for reference in oldReferences where newIDs.contains(reference.recordID) == false {
                if let old = relatedBackingData[property.name] as? [String: Any],
                   let oldModel = storedRelatedModel(
                       old[reference.recordID.recordName],
                       as: OtherModel.self
                   )
                {
                    updateInverseRelationship(
                        for: oldModel,
                        relation: relation,
                        adding: false
                    )
                }
            }
        }

        var references: [CKRecord.Reference] = []
        var relatedData: [String: Any] = [:]
        for model in arrayValue {
            let reference = CKRecord.Reference(
                recordID: model.recordID,
                action: relation?.referenceAction ?? .none
            )
            references.append(reference)
            relatedData[model.recordID.recordName] = model.persistentBackingData
        }

        record[property.name] = references as CKRecordValueProtocol
        relatedBackingData[property.name] = relatedData
        boundaryValues.removeValue(forKey: property.name)

        let cachedModels = arrayValue.map { AnyCloudKitModel($0) }
        cachedRelationships[property.name] = .collection(cachedModels)

        if let relation {
            for model in arrayValue {
                updateInverseRelationship(for: model, relation: relation, adding: true)
            }
        }
    }

    func preconditionFailureValue<Value>(_ propertyName: String) -> Value {
        preconditionFailure("Missing default value for relationship \(propertyName) of \(T.self)")
    }

    /// Casts a stored or default value to the property's declared type, and
    /// stops with a descriptive message when the types do not match.
    private func requireValue<Value>(_ value: Any?, named propertyName: String) -> Value {
        guard let typed = value as? Value else {
            let actual = value.map { String(describing: type(of: $0)) } ?? "nil"
            preconditionFailure(
                "Property '\(propertyName)' of \(T.self) expected a value of type \(Value.self) but found \(actual)"
            )
        }
        return typed
    }
}

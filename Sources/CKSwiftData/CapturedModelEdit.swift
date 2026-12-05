import Foundation

/// A change made through a bound model's setters, not yet staged in the record context.
struct CapturedModelEdit {
    let id: CloudRecordIdentifier
    let modelID: CloudModelIdentifier
    let values: [CloudFieldIdentifier: CloudRecordValue]
    let removedFields: Set<CloudFieldIdentifier>
}

extension CapturedModelEdit {
    /// The difference between two field projections, or `nil` when they match.
    init?(
        id: CloudRecordIdentifier,
        modelID: CloudModelIdentifier,
        localFields: [CloudFieldIdentifier: CloudRecordValue],
        baselineFields: [CloudFieldIdentifier: CloudRecordValue]
    ) {
        var values = [CloudFieldIdentifier: CloudRecordValue]()
        for (fieldID, value) in localFields where baselineFields[fieldID] != value {
            values[fieldID] = value
        }
        let removedFields = Set(baselineFields.keys).subtracting(localFields.keys)
        guard values.isEmpty == false || removedFields.isEmpty == false else { return nil }
        self.init(
            id: id,
            modelID: modelID,
            values: values,
            removedFields: removedFields
        )
    }
}

extension [CapturedModelEdit] {
    /// Folds later edits over earlier ones, ordered by record identifier.
    func merging(_ later: [CapturedModelEdit]) -> [CapturedModelEdit] {
        var merged = Dictionary(uniqueKeysWithValues: map { ($0.id, $0) })
        for edit in later {
            guard var existing = merged[edit.id] else {
                merged[edit.id] = edit
                continue
            }
            var values = existing.values
            var removedFields = existing.removedFields
            for fieldID in edit.removedFields {
                values.removeValue(forKey: fieldID)
                removedFields.insert(fieldID)
            }
            for (fieldID, value) in edit.values {
                removedFields.remove(fieldID)
                values[fieldID] = value
            }
            existing = CapturedModelEdit(
                id: existing.id,
                modelID: edit.modelID,
                values: values,
                removedFields: removedFields
            )
            merged[edit.id] = existing
        }
        return merged.values.sorted { $0.id < $1.id }
    }
}

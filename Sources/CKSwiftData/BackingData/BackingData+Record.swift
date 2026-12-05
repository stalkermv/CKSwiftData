import CloudKit

extension BackingData {
    var record: CKRecord {
        guard let backingData = self as? CKBackingData<Model> else {
            preconditionFailure(
                "Expected a CKBackingData<\(Model.self)> but found \(type(of: self)); only CKBackingData is supported"
            )
        }
        return backingData.record
    }
}

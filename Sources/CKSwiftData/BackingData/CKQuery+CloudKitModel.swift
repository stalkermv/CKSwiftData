import CloudKit

extension CKQuery {
    /// Use `NSPredicate(value: true)` if you want to query for all records of a given type.
    @available(swift 4.2)
    public convenience init<T: CloudKitModel>(recordType: T.Type, predicate: NSPredicate) {
        self.init(recordType: T.recordType, predicate: predicate)
    }
}

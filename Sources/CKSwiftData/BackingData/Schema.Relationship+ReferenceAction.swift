import CloudKit

extension Schema.Relationship {
    var referenceAction: CKRecord.ReferenceAction {
        switch deleteRule {
        case .cascade:
            return .deleteSelf
        case .nullify:
            return .none
        case .deny:
            return .none
        case .noAction:
            return .none
        @unknown default:
            return .none
        }
    }
}

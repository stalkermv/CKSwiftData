import CloudKit

extension CKBackingData {
    enum AnyCachedRelationship: Hashable {
        case single(AnyCloudKitModel)
        case collection([AnyCloudKitModel])

        func models<Model: CloudKitModel>(_ modelType: Model.Type) -> [Model] {
            switch self {
            case let .single(model):
                (model.boxed as? Model).map { [$0] } ?? []
            case let .collection(models):
                models.compactMap { $0.boxed as? Model }
            }
        }
    }
}

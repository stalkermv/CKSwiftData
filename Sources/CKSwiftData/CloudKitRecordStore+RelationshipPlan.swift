import Foundation

public extension CloudKitRecordStore {
    func apply(
        _ plan: CloudRelationshipPersistencePlan,
        atomic: Bool = true,
        retryPolicy: CloudRetryPolicy = .none
    ) async throws -> CloudModifyResult {
        try await modify(
            saving: plan.saving,
            deleting: plan.deletingEdges + plan.deletingRecords,
            atomic: atomic,
            retryPolicy: retryPolicy
        )
    }
}

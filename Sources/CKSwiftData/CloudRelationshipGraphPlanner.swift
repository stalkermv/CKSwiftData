import Foundation

/// Computes cycle-safe edge mutations from old/new relationship collections.
public struct CloudRelationshipGraphPlanner: Sendable {
    public let edgeModelID: CloudModelIdentifier
    public let sourceField: CloudFieldIdentifier
    public let relationshipField: CloudFieldIdentifier
    public let targetField: CloudFieldIdentifier
    public let positionField: CloudFieldIdentifier?

    public init(
        edgeModelID: CloudModelIdentifier,
        sourceField: CloudFieldIdentifier,
        relationshipField: CloudFieldIdentifier,
        targetField: CloudFieldIdentifier,
        positionField: CloudFieldIdentifier? = nil
    ) {
        self.edgeModelID = edgeModelID
        self.sourceField = sourceField
        self.relationshipField = relationshipField
        self.targetField = targetField
        self.positionField = positionField
    }

    public func plan(_ change: CloudRelationshipChange) throws -> CloudRelationshipPersistencePlan {
        try plan([change])
    }

    public func plan(
        _ changes: [CloudRelationshipChange]
    ) throws -> CloudRelationshipPersistencePlan {
        var saves = [CloudRecordMutation]()
        var deletes = [CloudRecordIdentifier]()
        for change in changes {
            let new = Set(change.newTargets)
            for (index, target) in change.newTargets.enumerated() {
                let edge = try CloudRelationshipEdge(
                    source: change.source,
                    relationship: change.relationship,
                    target: target,
                    position: change.ordering == .stable ? Int64(index) : nil
                )
                let id = try edge.recordID(edgeModelID: edgeModelID)
                var values: [CloudFieldIdentifier: CloudRecordValue] = [
                    sourceField: .reference(change.source),
                    relationshipField: .string(change.relationship.rawValue),
                    targetField: .reference(target)
                ]
                if let positionField, let position = edge.position {
                    values[positionField] = .int64(position)
                }
                try saves.append(CloudRecordMutation(
                    id: id,
                    modelID: edgeModelID,
                    values: values,
                    policy: .upsert
                ))
            }
            for target in change.oldTargets where new.contains(target) == false {
                let edge = try CloudRelationshipEdge(
                    source: change.source,
                    relationship: change.relationship,
                    target: target
                )
                try deletes.append(edge.recordID(edgeModelID: edgeModelID))
            }
        }
        saves.sort { $0.id.recordName < $1.id.recordName }
        deletes.sort { $0.recordName < $1.recordName }
        return try CloudRelationshipPersistencePlan(
            saving: saves,
            deletingEdges: deletes
        )
    }

    public func planDelete(
        source: CloudRecordIdentifier,
        relationship: CloudFieldIdentifier,
        targets: [CloudRecordIdentifier],
        deleteRule: CloudDeleteRule
    ) throws -> CloudRelationshipPersistencePlan {
        let change = try CloudRelationshipChange(
            source: source,
            relationship: relationship,
            oldTargets: targets,
            newTargets: []
        )
        let edgePlan = try plan(change)
        switch deleteRule {
        case .noAction, .nullify:
            return edgePlan
        case .cascade:
            return try CloudRelationshipPersistencePlan(
                saving: edgePlan.saving,
                deletingEdges: edgePlan.deletingEdges,
                deletingRecords: targets
            )
        case .deny:
            guard targets.isEmpty else {
                throw CloudRelationshipGraphError.denyDelete(source, relationship)
            }
            return edgePlan
        }
    }
}

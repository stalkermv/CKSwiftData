import Foundation

extension CloudModelContext {
    struct FetchStartCapture {
        let fields: [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]]
        let edits: [CapturedModelEdit]
    }

    func captureModelFields() throws -> [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]] {
        var fields = [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]]()
        for (id, model) in models {
            let state = recordContext.state(for: id)
            guard state != .detached else { continue }
            fields[id] = try model.cloudRecordSnapshot(in: zone).fields
        }
        return fields
    }

    func captureModelFieldsForFetch() throws -> [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]] {
        var fields = [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]]()
        for (id, model) in models {
            let state = recordContext.state(for: id)
            guard state == .clean || state == .dirty else { continue }
            fields[id] = try model.cloudRecordSnapshot(in: zone).fields
        }
        return fields
    }

    func captureFetchStartState() throws -> FetchStartCapture {
        var fields = [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]]()
        var edits = [CapturedModelEdit]()
        for (id, model) in models {
            let state = recordContext.state(for: id)
            guard state == .clean || state == .dirty else { continue }
            let local = try model.cloudRecordSnapshot(in: zone)
            fields[id] = local.fields
            guard let baseline = recordContext.snapshot(for: id) else { continue }
            if let edit = CapturedModelEdit(
                id: id,
                modelID: local.modelID,
                localFields: local.fields,
                baselineFields: baseline.fields
            ) {
                edits.append(edit)
            }
        }
        return FetchStartCapture(fields: fields, edits: edits)
    }

    func captureDirectModelEditsRelativeToCurrentSnapshots() throws -> [CapturedModelEdit] {
        var edits = [CapturedModelEdit]()
        for (id, model) in models {
            let state = recordContext.state(for: id)
            guard state == .clean || state == .dirty,
                  let baseline = recordContext.snapshot(for: id) else { continue }
            let local = try model.cloudRecordSnapshot(in: zone)
            if let edit = CapturedModelEdit(
                id: id,
                modelID: local.modelID,
                localFields: local.fields,
                baselineFields: baseline.fields
            ) {
                edits.append(edit)
            }
        }
        return edits
    }

    func captureDirectModelEditsMadeSince(
        _ starts: [CloudRecordIdentifier: [CloudFieldIdentifier: CloudRecordValue]],
        includingDirtyModels: Bool = false
    ) throws -> [CapturedModelEdit] {
        var edits = [CapturedModelEdit]()
        for (id, startFields) in starts {
            let state = recordContext.state(for: id)
            guard state == .clean || (includingDirtyModels && state == .dirty),
                  let model = models[id] else { continue }
            let local = try model.cloudRecordSnapshot(in: zone)
            if let edit = CapturedModelEdit(
                id: id,
                modelID: local.modelID,
                localFields: local.fields,
                baselineFields: startFields
            ) {
                edits.append(edit)
            }
        }
        return edits
    }
}

import CKSwiftData

extension CloudSchema {
    /// A schema with one model that has a single required scalar field.
    init(modelID: CloudModelIdentifier, requiredField: CloudFieldIdentifier) throws {
        let attribute = try CloudAttributeSchema(
            id: requiredField,
            recordName: requiredField,
            kind: .scalar,
            optionality: .required
        )
        let model = try CloudModelSchema(
            id: modelID,
            recordType: modelID,
            fields: [.attribute(attribute)]
        )
        try self.init(models: [model])
    }
}

extension CloudStoreConfiguration {
    static func privateTestZone() throws -> CloudStoreConfiguration {
        try CloudStoreConfiguration(
            containerIdentifier: CloudContainerIdentifier("iCloud.example.Tests"),
            location: .privateDatabase(.custom(CloudZoneIdentifier("private")))
        )
    }
}

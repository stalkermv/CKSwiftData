import CKSwiftData
import Testing

@Suite("Macro-generated models")
@MainActor
struct MacroCompileTests {
    @Test
    func scalarModelExpansionProvidesWorkingStorageAndMetadata() throws {
        let model = MacroCompileFixture()

        #expect(model.title == "")
        model.title = "hello"
        #expect(model.title == "hello")
        #expect(MacroCompileFixture.recordType == "ExplicitTask")
        #expect(MacroCompileFixture.cloudSchemaVersion == 3)
        #expect(MacroCompileFixture.cloudModelRuntimeMetadataIsStable)
        #expect(MacroCompileFixture.schemaMetadata.count == 2)
        #expect(MacroCompileFixture.schemaMetadata[0].name == "title")
        let metadata = try #require(MacroCompileFixture.schemaMetadata[0].metadata as? Schema.Attribute)
        #expect(metadata.options == [.unique])
        #expect(metadata.originalName == "legacy_title")
        #expect(String(describing: metadata.valueType) == "String")
        #expect(metadata.defaultValue as? String == "")
        let optionalMetadata = try #require(MacroCompileFixture.schemaMetadata[1].metadata as? Schema.Attribute)
        #expect(optionalMetadata.isOptional)
    }

    @Test
    func generatedModelUsesTypedContainerContextForRoundTrip() async throws {
        let schema = try CloudSchema(models: [MacroCompileFixture.cloudModelSchema()])
        let client = try CKSwiftDataTesting.InMemoryCloudDatabaseClient()
        let configuration = try CloudStoreConfiguration(
            containerIdentifier: CloudContainerIdentifier("iCloud.example.Tests"),
            location: .privateDatabase(.default)
        )
        let container = try CloudModelContainer(
            schema: schema,
            configuration: configuration,
            client: client
        )
        let model = MacroCompileFixture()
        model.title = "typed"

        try container.mainContext.insert(model)
        let saved = try await container.mainContext.save()
        #expect(saved.saved.count == 1)
        #expect(try container.mainContext.state(for: model) == .clean)

        let descriptor = try CloudFetchDescriptor<MacroCompileFixture>(limit: 10)
        let page = try await container.mainContext.fetch(descriptor)
        #expect(page.models.count == 1)
        #expect(page.models[0] === model)
        #expect(page.models[0].title == "typed")
    }
}

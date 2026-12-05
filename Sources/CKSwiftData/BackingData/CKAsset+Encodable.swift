import CloudKit

extension CKAsset {
    /// Encodes `value` to a uniquely named temporary file and wraps it in an
    /// asset. Every call writes to its own directory, so concurrent or repeated
    /// calls with the same `fileName` never overwrite each other.
    convenience init(
        encodable value: some Encodable,
        fileName: String,
        fileExtension: String,
        encoder: JSONEncoder = JSONEncoder()
    ) throws {
        let data = try encoder.encode(value)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CKSwiftData", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("\(fileName).\(fileExtension)")
        try data.write(to: fileURL)
        self.init(fileURL: fileURL)
    }
}

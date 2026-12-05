import Foundation
import Logging

private extension Logger {
    static let merging = Logger(label: "CKSwiftData.Merging")
}

extension CloudRecordContext {
    /// Builds a merged record from parts that were already validated. A failure
    /// means that invariant is broken, so it is reported instead of passing silently.
    func validated<Record>(_ build: () throws -> Record) -> Record? {
        do {
            return try build()
        } catch {
            Logger.merging.error("A merged record failed validation.", metadata: ["error": "\(error)"])
            assertionFailure("A merged record failed validation: \(error)")
            return nil
        }
    }
}

import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

extension SyntaxProtocol {
    func debug(_ message: String) throws {
        throw DiagnosticsError(
            syntax: self,
            message: "Model macro can only be applied to classes",
            id: .missingInitializer
        )
    }
}

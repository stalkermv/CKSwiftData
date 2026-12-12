import CoreFoundation
import Foundation

/// Decodes CloudKit's NSNumber-backed scalar values without allowing Swift's
/// numeric bridging to erase the value's original kind. In particular, a
/// `__NSCFBoolean` and an integral `Double` both satisfy `as? Int64` unless
/// the Objective-C number type is inspected first.
extension CloudRecordValue {
    init?(boxedNumber rawValue: Any) {
        guard let number = rawValue as? NSNumber else { return nil }
        switch String(cString: number.objCType) {
        case "c", "B":
            // `objCType == "c"` is also used by NSNumber(Int8), while true
            // booleans are CFBoolean instances. Inspect the CF identity before
            // treating a char-sized number as a flag.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .int64(number.int64Value)
            }
        case "d", "f":
            self = .double(number.doubleValue)
        case "q", "Q", "i", "I", "s", "S", "l", "L":
            self = .int64(number.int64Value)
        default:
            return nil
        }
    }
}

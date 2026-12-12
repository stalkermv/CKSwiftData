import Foundation

extension AnyKeyPath {
    var _rootType: Any.Type {
        Self.rootType
    }

    var _valueType: Any.Type {
        Self.valueType
    }
}

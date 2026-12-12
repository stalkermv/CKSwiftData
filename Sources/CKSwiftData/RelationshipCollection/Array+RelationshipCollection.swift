import Foundation

extension Array: RelationshipCollection where Element: CloudKitModel {
    public typealias PersistentElement = Element
}

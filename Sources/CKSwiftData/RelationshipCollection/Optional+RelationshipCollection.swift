import Foundation

extension Optional: RelationshipCollection
    where Wrapped: Sequence, Wrapped.Element: CloudKitModel
{
    public typealias PersistentElement = Wrapped.Element
}

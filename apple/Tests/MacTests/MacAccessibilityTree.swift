import AppKit

/// The objects of a view's accessibility tree, the view first. SwiftUI's elements answer the selectors without declaring
/// the protocol, so they are read by name.
@MainActor
func accessibilityTree(below element: Any?) -> [NSObject] {
  guard let object = element as? NSObject else { return [] }
  let children = accessibilityRead("accessibilityChildren", of: object) as? [Any] ?? []
  return [object] + children.flatMap { accessibilityTree(below: $0) }
}

/// What the object answers to this accessibility selector; nil when it has none.
@MainActor
func accessibilityRead(_ name: String, of object: NSObject) -> Any? {
  object.responds(to: Selector(name)) ? object.value(forKey: name) : nil
}

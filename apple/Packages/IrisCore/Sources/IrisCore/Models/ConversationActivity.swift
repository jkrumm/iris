import Foundation

/// The conversation on screen, handed to the owner's other device (Handoff): the memo's id and the server it lives on. No title
/// of the conversation and no draft travel along, and nothing is indexed.
public struct ConversationActivity: Sendable, Equatable {
  /// Also listed under `NSUserActivityTypes` in both apps (`apple/project.yml`).
  public static let type = "com.jkrumm.iris.conversation"
  private static let memoKey = "memo"
  private static let serverKeyKey = "server"

  public let memoID: String
  /// The short digest of the server's address (`ConnectionCredentials.serverKey`), never the address or a token.
  public let serverKey: String

  public init(memoID: String, serverKey: String) {
    self.memoID = memoID
    self.serverKey = serverKey
  }

  /// `nil` for another type and for an activity without a memo id or a server key.
  public init?(_ activity: NSUserActivity) {
    guard activity.activityType == Self.type,
      let memoID = activity.userInfo?[Self.memoKey] as? String, !memoID.isEmpty,
      let serverKey = activity.userInfo?[Self.serverKeyKey] as? String, !serverKey.isEmpty
    else { return nil }
    self.init(memoID: memoID, serverKey: serverKey)
  }

  public var userInfo: [String: String] { [Self.memoKey: memoID, Self.serverKeyKey: serverKey] }

  /// The one place that makes an activity ours: offered to the other device, kept out of search and suggestions.
  public func write(to activity: NSUserActivity) {
    activity.title = "Iris"
    activity.userInfo = userInfo
    activity.requiredUserInfoKeys = Set(userInfo.keys)
    // What the Mac's main window matches on (`handlesExternalEvents`).
    activity.targetContentIdentifier = Self.type
    activity.isEligibleForHandoff = true
    activity.isEligibleForSearch = false
    activity.isEligibleForPublicIndexing = false
    #if os(iOS)
      activity.isEligibleForPrediction = false
    #endif
  }

  /// What a device does with an activity it was handed.
  public enum Arrival: Sendable, Equatable {
    case open(ConversationLink)
    /// The memo is on a server this device is not connected to: nothing opens.
    case otherServer
  }

  /// `nil` when the activity is not a conversation. With nothing saved (`serverKey` nil) it opens, and the router says what is
  /// missing.
  public static func arrival(of activity: NSUserActivity, serverKey: String?) -> Arrival? {
    guard let handed = ConversationActivity(activity) else { return nil }
    if let serverKey, serverKey != handed.serverKey { return .otherServer }
    return .open(ConversationLink(memoID: handed.memoID))
  }
}

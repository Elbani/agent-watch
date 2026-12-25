import AppIntents

/// The Allow and Deny buttons. The system runs this in the app's process, not the widget's,
/// and only if the app is signed with a Developer ID or another certificate that has a team.
struct DecisionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer a permission request"
    static let isDiscoverable = false

    @Parameter(title: "Request") var requestID: String
    @Parameter(title: "Allow") var allow: Bool

    init() {}
    init(requestID: String, allow: Bool) {
        self.requestID = requestID
        self.allow = allow
    }

    func perform() async throws -> some IntentResult {
        await DecisionRouter.shared.decide(requestID, allow)
        return .result()
    }
}

@MainActor
final class DecisionRouter {
    static let shared = DecisionRouter()
    /// Set by the app at launch. It stays empty in the widget process, where a decision does nothing.
    /// Marked as main-actor itself. Otherwise the intent would run it on a background thread.
    var decide: @MainActor (String, Bool) -> Void = { _, _ in }
}

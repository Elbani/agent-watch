import Foundation

/// The links the island's rows and buttons open. They work however the app is signed, unlike an App Intent.
/// Any web page can open one too, so a link can never approve anything.
enum AppLink: Equatable {
    case show, clear, open(session: String)

    var url: URL {
        switch self {
        case .show: URL(string: "agentwatch://show")!
        case .clear: URL(string: "agentwatch://clear")!
        case .open(let id): URL(string: "agentwatch://open")!.appending(queryItems: [.init(name: "session", value: id)])
        }
    }

    init(_ url: URL?) {
        let link = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        switch link?.host {
        case "clear": self = .clear
        case "open": self = link?.queryItems?.first { $0.name == "session" }?.value.map { .open(session: $0) } ?? .show
        default: self = .show
        }
    }
}

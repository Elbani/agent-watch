import ActivityKit
import Foundation
import SwiftUI

/// What the Dynamic Island (or the menu bar, on Macs without one) shows.
/// ActivityKit caps this at a few kilobytes, so strings are shortened before they get here.
struct AgentActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var sessions: [Row]
        var total: Int
        var waiting: Int
        var working: Int
        /// When the longest running one began. It may not be among the few sessions above.
        var workingSince: Date?
        /// Of the ended ones, how many were stopped by an error.
        var failed = 0
        /// Widens the real island, so macOS moves menu bar icons out of the way of the always-open card on top of it.
        var reserve = false
        var request: Request?

        var count: String { total == 1 ? "1 agent" : "\(total) agents" }
        var headline: String { waiting > 0 ? "\(waiting) waiting" : failed > 0 ? "\(failed) stopped by an error" : working > 0 ? "\(working) working" : "All done" }
        /// The only agent, with nothing to approve. It gets a bigger layout of its own.
        var solo: Row? { total == 1 && request == nil ? sessions.first : nil }
        /// Ended ones you haven't seen yet, failed ones included.
        var ended: Int { total - waiting - working }
        var finished: Int { ended - failed }
        /// Busy, failed and finished ones are counted apart. This is how many of those kinds there are.
        var kinds: Int { [total - ended, failed, finished].count { $0 > 0 } }
        /// There's no room for the button below a request.
        var canClear: Bool { ended > 0 && request == nil }
        /// How many there are besides the ones listed.
        func more(than shown: Int) -> Int { max(0, total - shown - (request == nil ? 0 : 1)) }
        var status: Status { waiting > 0 ? .waiting : failed > 0 ? .failed : working > 0 ? .working : .done }
    }

    struct Row: Codable, Hashable, Identifiable {
        var id: String
        var name: String
        var status: Status
        var detail: String
        var symbol: String
        /// Path of the app it runs in, for its icon.
        var app: String?
        /// When the current stretch of work began.
        var since: Date
        /// When it finished, which stops the clock.
        var until: Date?
    }

    struct Request: Codable, Hashable {
        var id: String
        var project: String
        var title: String
        var symbol: String
        var app: String?
        var text: String
        /// False when the island can't show everything being approved. It then offers Review, not Allow.
        var canAllowHere: Bool
    }

    enum Status: String, Codable, Hashable {
        case working, waiting, question, done, failed

        var isOver: Bool { self == .done || self == .failed }

        var color: Color {
            switch self {
            case .working: .blue
            case .waiting, .question: .orange
            case .done: .green
            case .failed: .red
            }
        }
    }
}

import Foundation

/// A snapshot of one operation. Keep only the latest check and latest review in memory.
struct RunActivity {
    enum Decision: String {
        case ordinary = "Ordinary"
        case spam = "Moved to Spam"
        case starred = "Starred"
        case alreadyStarred = "Already starred"
        case suggestSpam = "Spam recommended"
        case suggestStar = "Star recommended"
        case correction = "Kept your decision"
        case inSpam = "Already in Spam"
    }

    struct Review {
        let id: String
        let account: String
        let subject: String
        let decision: Decision
        let reason: String

        init(_ message: MailMessage, _ decision: Decision, _ reason: String) {
            id = message.shortHex
            account = message.accountID
            subject = message.subject.isEmpty ? "(No subject)" : String(message.subject.prefix(300))
            self.decision = decision
            self.reason = String(reason.prefix(800))
        }
    }

    let started = Date()
    var finished = Date()
    var stopped = false
    var incomplete = false
    var checked = 0
    var arrivals = 0
    var pending: Int?
    var reviews = [Review]()
    var other = [String]()
    private(set) var moved = 0
    private(set) var starred = 0
    private(set) var recommendations = 0

    mutating func record(_ review: Review) {
        reviews.append(review)
        switch review.decision {
        case .spam: moved += 1
        case .starred: starred += 1
        case .suggestSpam, .suggestStar: recommendations += 1
        default: break
        }
    }

    var summary: String {
        let time = finished.formatted(date: Calendar.current.isDateInToday(finished) ? .omitted : .abbreviated, time: .shortened)
        let prefix = stopped ? "Stopped at" : incomplete ? "Incomplete at" : reviews.isEmpty && checked > 0 ? "Checked at" : "Last run"
        var parts = ["\(prefix) \(time)"]
        if !reviews.isEmpty {
            parts.append("\(reviews.count) reviewed")
            if moved > 0 { parts.append("\(moved) moved to Spam") }
            if starred > 0 { parts.append("\(starred) starred") }
            if recommendations > 0 { parts.append("\(recommendations) suggested") }
        } else if arrivals > 0 {
            parts.append("\(arrivals) new in Inbox")
        } else if checked > 0 && !stopped && !incomplete {
            parts.append("No new mail")
        }
        if reviews.isEmpty, let action = other.first { parts.append(action) }
        if checked == 0 && reviews.isEmpty && other.isEmpty && !stopped && !incomplete {
            parts.append("No messages reviewed")
        }
        if let pending, pending > 0 || stopped { parts.append("\(pending) pending") }
        return parts.joined(separator: " · ")
    }
}

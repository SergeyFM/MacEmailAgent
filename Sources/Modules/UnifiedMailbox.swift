import Foundation

/// A display folder maps each participating account to its own exact path.
/// Keys are independent of titles, so a custom "Trash" cannot become a role.
struct UnifiedFolder: Equatable {
    let key: String
    let title: String
    var paths: [String: String] = [:]
    var canFile: Bool = true

    static func catalog(_ ctx: AppContext) throws -> [UnifiedFolder] {
        let roles = ["INBOX", "Sent", "Drafts", "Archive", "All Mail", "Flagged", "Spam", "Trash"]
        var result = [String: UnifiedFolder]()
        for account in ctx.settings.settings.accounts {
            let id = account.id
            let pop = account.provider == "pop3"
            var boxes = try ctx.store.mailboxes(accountID: id)
            let spam = ctx.sync.spamMailbox(accountID: id)
            let trash = ctx.sync.trashMailbox(accountID: id)
            if pop && !boxes.contains(where: { $0.name == spam }) {
                boxes.append((spam, ""))
            }
            boxes.removeAll { $0.attributes.lowercased().contains("\\noselect") && !(pop && $0.name == spam) }
            // Index flags once. An ambiguous advertised role must not silently
            // select the first alphabetical folder as a bulk destination.
            let attributes = ["\\junk": "Spam", "\\spam": "Spam", "\\trash": "Trash",
                              "\\sent": "Sent", "\\drafts": "Drafts", "\\archive": "Archive",
                              "\\all": "All Mail", "\\flagged": "Flagged"]
            var advertised = [String: Set<String>]()
            var byRole = [String: Set<String>]()
            for box in boxes {
                for flag in box.attributes.lowercased().split(separator: " ") {
                    guard let role = attributes[String(flag)] else { continue }
                    advertised[box.name, default: []].insert(role)
                    byRole[role, default: []].insert(box.name)
                }
            }
            func uniqueName(_ name: String) -> String? {
                let hits = boxes.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                return hits.count == 1 ? hits[0].name : nil
            }
            func uniqueRole(_ role: String) -> String? {
                guard let paths = byRole[role], paths.count == 1 else { return nil }
                return paths.first
            }
            var targets = [String: String]()
            targets["INBOX"] = uniqueName("INBOX")
            targets["Sent"] = uniqueName(account.sentFolderName)
            if targets["Sent"] == nil && ["", "sent"].contains(account.sentFolderName.lowercased()) {
                targets["Sent"] = uniqueRole("Sent")
            }
            for role in ["Archive", "Drafts", "All Mail", "Flagged"] {
                targets[role] = uniqueRole(role)
                if byRole[role] == nil && ["Archive", "Drafts"].contains(role) {
                    targets[role] = uniqueName(role)
                }
            }
            if let trash, (byRole["Trash"]?.count ?? 0) <= 1 ||
                trash.caseInsensitiveCompare(account.trashFolderName) == .orderedSame {
                targets["Trash"] = trash
            }
            if ((byRole["Spam"]?.count ?? 0) <= 1 || !account.spamFolderName.isEmpty) &&
                spam.caseInsensitiveCompare(account.trashFolderName) != .orderedSame {
                targets["Spam"] = spam
            }
            for box in boxes {
                let name = box.name
                let matches = Set(targets.compactMap { $0.value == name ? $0.key : nil })
                let marked = advertised[name] ?? []
                let conflict = matches.count > 1 || !marked.isSubset(of: matches)
                let key: String
                let label: String
                let isolated = !matches.contains("INBOX") && (conflict || (matches.isEmpty && name == spam))
                if matches.contains("INBOX") {
                    key = "INBOX"
                    label = "Inbox"
                } else if isolated {
                    key = "isolated:\(id.utf8.count):\(id):" + name
                    label = "\(name) · \(id)"
                } else if let role = matches.first {
                    key = role
                    label = role
                } else {
                    key = "path:" + name
                    let reserved = roles.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
                    label = reserved ? "\(name) (folder)" : name
                }
                var folder = result[key] ?? UnifiedFolder(key: key, title: label)
                folder.paths[id] = name
                folder.canFile = !isolated && !["All Mail", "Flagged"].contains(key)
                result[key] = folder
            }
        }
        return result.values.sorted {
            let a = roles.firstIndex(of: $0.key) ?? roles.count
            let b = roles.firstIndex(of: $1.key) ?? roles.count
            return a == b ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : a < b
        }
    }

    func supports(_ accounts: Set<String>) -> Bool {
        canFile && !accounts.isEmpty && accounts.allSatisfy { paths[$0] != nil }
    }
}

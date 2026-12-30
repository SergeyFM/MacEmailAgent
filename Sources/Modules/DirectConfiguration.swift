import Foundation

/// Apply only supplied settings. Accounts and profiles are keyed by stable ID,
/// so adding a mailbox never removes other accounts or their credentials.
enum DirectConfiguration {
    typealias Object = [String: Any]
    enum Invalid: Error { case changes }

    private static func object<T: Encodable>(_ value: T) throws -> Object {
        let data = try JSONEncoder().encode(value)
        guard let result = try JSONSerialization.jsonObject(with: data) as? Object else { throw Invalid.changes }
        return result
    }

    private static func merge(_ edits: Object, into base: Object) throws -> Object {
        var result = base
        for (key, value) in edits {
            guard base[key] != nil, !(value is NSNull) else { throw Invalid.changes }
            if key == "reasoningByModel", let levels = value as? [String: String] {
                result[key] = levels
            } else if let nested = base[key] as? Object {
                guard let fields = value as? Object else { throw Invalid.changes }
                result[key] = try merge(fields, into: nested)
            } else {
                result[key] = value
            }
        }
        return result
    }

    private static func updateList(_ edits: Any, existing: Any?, template: Object) throws -> [Object] {
        guard let items = edits as? [Object], !items.isEmpty,
              var rows = existing as? [Object] else { throw Invalid.changes }
        var seen = Set<String>()
        for item in items {
            guard let id = item["id"] as? String, !id.isEmpty, seen.insert(id).inserted else { throw Invalid.changes }
            if let index = rows.firstIndex(where: { $0["id"] as? String == id }) {
                rows[index] = try merge(item, into: rows[index])
            } else {
                rows.append(try merge(item, into: template))
            }
        }
        return rows
    }

    static func applying(_ input: Data, to current: AppSettings) throws -> AppSettings {
        guard var edits = try JSONSerialization.jsonObject(with: input) as? Object,
              !edits.isEmpty, edits["schemaVersion"] == nil else { throw Invalid.changes }
        var base = try object(current)
        if let accounts = edits.removeValue(forKey: "accounts") {
            base["accounts"] = try updateList(accounts, existing: base["accounts"],
                                               template: object(AccountSettings(id: "", host: "")))
        }
        if var llm = edits["llm"] as? Object, var saved = base["llm"] as? Object {
            if let profiles = llm.removeValue(forKey: "profiles") {
                saved["profiles"] = try updateList(profiles, existing: saved["profiles"], template: object(LLMProfile()))
            }
            if llm["activeProfileID"] != nil && saved["activeProfileID"] == nil { saved["activeProfileID"] = "" }
            base["llm"] = saved
            edits["llm"] = llm
        }
        let data = try JSONSerialization.data(withJSONObject: merge(edits, into: base))
        let candidate = try JSONDecoder().decode(AppSettings.self, from: data)
        if let id = candidate.llm.activeProfileID, !candidate.llm.profiles.contains(where: { $0.id == id }) {
            throw Invalid.changes
        }
        return candidate
    }
}

import Foundation

/// Run only against the private SQLite snapshot created by folder-audit.sh.
@main
struct FolderAudit {
    static func main() async throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let settings = try SettingsStore.load(from: SettingsStore.defaultPath)
        guard let account = settings.accounts.first(where: { $0.id == CommandLine.arguments[2] }),
              account.provider == "imap", account.useTLS else { exit(2) }
        let ctx = try AppContext.make(directory: dir)
        try ctx.settings.replace(settings)
        for pass in 1...2 {
            let r = try await ctx.sync.deltaSync(account)
            print("Pass", pass, "fetched", r.fetched, "arrivals", r.newUIDs.count)
            if let error = r.error { print(error); exit(3) }
            if pass == 2 && r.fetched != 0 { exit(4) }
        }
        let client = try await ctx.sync.client(for: account)
        var mismatch = false
        for box in try await client.listMailboxes() where !box.attributes.contains("\\Noselect") {
            _ = try await client.select(box.name, examine: true)
            let live = try await client.searchUID("UNDELETED").sorted()
            let flags = try ctx.store.cachedFlags(accountID: account.id, mailbox: box.name)
            let local = Set(flags.filter { !$0.value.contains("\\Deleted") }.keys)
            let limit = box.name.uppercased() == "INBOX" ? account.initialSyncLimit : live.count
            let missing = Set(live.suffix(limit)).subtracting(local)
            let extra = local.subtracting(live)
            print(box.name, "live", live.count, "cached", local.count, "missing", missing.count, "extra", extra.count)
            mismatch = mismatch || !missing.isEmpty || !extra.isEmpty
        }
        await client.disconnect()
        if mismatch { exit(5) }
    }
}

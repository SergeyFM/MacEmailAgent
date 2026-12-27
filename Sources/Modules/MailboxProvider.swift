// MailboxProvider.swift — the seam between SyncEngine and the mailbox
// protocol (SPEC §1 decision: IMAP-only at first but "architecturally easy
// to add other later"). IMAP is the reference implementation; POP3 is the
// second, read-mostly one. Providers advertise what they can do so the sync
// layer can skip server writes instead of failing (a POP3 mailbox simply
// never moves, flags, or receives Sent copies — logged, not crashed).

import Foundation

protocol ProviderCapabilities {
    var canFlag: Bool { get }
    var canMove: Bool { get }
    var canAppend: Bool { get }
    var canExpunge: Bool { get }
}

struct IMAPCapabilities: ProviderCapabilities {
    let canFlag = true
    let canMove = true
    let canAppend = true
    let canExpunge = true
    init() {}
}

struct POP3Capabilities: ProviderCapabilities {
    let canFlag = false
    let canMove = false
    let canAppend = false
    let canExpunge = true   // DELE is part of the protocol
    init() {}
}

enum MailboxError: Error, CustomStringConvertible {
    case notSupported(String)

    var description: String {
        switch self {
        case .notSupported(let what): return "mailbox: \(what) not supported by this provider"
        }
    }
}

/// What SyncEngine talks to. Requirement signatures mirror IMAPClient's so
/// the actor conforms without changes beyond the two computed properties.
protocol MailboxProvider: AnyObject {
    var providerLabel: String { get }
    var capabilities: ProviderCapabilities { get }
    var isConnected: Bool { get async }

    func connect(timeoutSeconds: Int) async throws
    func disconnect() async
    func login(username: String, password: String) async throws
    func xoauth2(username: String, token: String) async throws

    func listMailboxes() async throws -> [IMAPMailbox]
    func select(_ mailbox: String, examine: Bool) async throws -> SelectResult
    func searchUID(_ criteria: String) async throws -> [Int]
    func fetch(uids: [Int], includeBody: Bool) async throws -> [FetchedMessage]

    func store(uids: [Int], add: [String], remove: [String], silent: Bool) async throws
    func copy(uids: [Int], to mailbox: String) async throws -> Int?
    func append(mailbox: String, flags: [String], literal: String) async throws -> [String]
    func expunge() async throws
}

extension MailboxProvider {
    func xoauth2(username: String, token: String) async throws {
        throw MailboxError.notSupported("AUTH XOAUTH2")
    }
    func store(uids: [Int], add: [String], remove: [String], silent: Bool) async throws {
        throw MailboxError.notSupported("STORE")
    }
    func copy(uids: [Int], to mailbox: String) async throws -> Int? {
        throw MailboxError.notSupported("COPY")
    }
    func append(mailbox: String, flags: [String], literal: String) async throws -> [String] {
        throw MailboxError.notSupported("APPEND")
    }
    func expunge() async throws {
        throw MailboxError.notSupported("EXPUNGE")
    }
}

extension IMAPClient: MailboxProvider {
    nonisolated var providerLabel: String { "imap" }
    nonisolated var capabilities: ProviderCapabilities { IMAPCapabilities() }

    /// Forwarding witness: IMAPClient.fetch carries extra defaulted parameters
    /// (items / timeoutSeconds) which the protocol form does not name.
    func fetch(uids: [Int], includeBody: Bool) async throws -> [FetchedMessage] {
        try await self.fetch(uids: uids, items: "ENVELOPE FLAGS RFC822.SIZE",
                             includeBody: includeBody)
    }

    func expunge() async throws {
        _ = try await command("EXPUNGE")
    }
}
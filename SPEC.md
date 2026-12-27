# MacEmailAgent product specification

The primary job of MacEmailAgent is to sort spam in the background using a local model. Users can keep their existing email app. The second priority is answering questions about messages, summarizing new arrivals and explaining sorting decisions. Reading and organizing messages support review and correction. The app supports one local user with one or more accounts. [USER_REQUIREMENTS.md](USER_REQUIREMENTS.md) provides the acceptance scenarios. [STATUS.md](STATUS.md) records verification and unresolved issues.

## 1. Application lifecycle

The Swift/AppKit application requires macOS 14 or later. A fresh profile contains no accounts. Launch displays cached mail without starting an agent pass. The timer defaults to off. A startup preference can restore the saved state. Closing the window leaves monitoring active. The Dock and envelope menu reopen the same window. Quit ends the process. The app does not install a daemon.

The menu bar offers Open Mail, Sync, timer control, Run, Stop, Finish & stop, chat, log, learning, reports and settings. The status area displays activity, errors and the next scheduled run. The timer interval is 10–600 seconds.

## 2. Receiving and identity

Each account has a unique ID, provider, credentials, server, transport settings, initial Inbox limit, folder mapping and SMTP configuration. IMAP is the synchronized provider. POP3 uses UIDL and local folder and star state. Account testing lists folders without sorting mail.

Sync retrieves changes without triggering classification. Messages marked \Deleted on IMAP stay hidden from folder lists, counts and classification queues. Sync reconciles deletion and restoration flags on cached messages without expunging them. Sync compares each folder’s active UIDs with the cache, including older gaps. Matching Message-IDs in different folders never suppress a live UID. Recovered historical headers start Done and do not increment arrival counts. The initial Inbox limit is 1,500 by default. Other IMAP folders load all active headers. Existing messages start Done. New Inbox messages start pending. Other folders are available for inspection and explicit processing. Fetch source and bodies on demand with BODY.PEEK. Reading changes neither Star nor Done. A failed transfer must identify the account.

A cached message is addressed by account, folder and UID. The UI shows a stable hexadecimal ID beginning at #10. Keep each short ID unique, retain it on app-initiated moves and never reassign an expired ID. Move its notes and examples with the cached message when the destination UID changes. Serialize operations that depend on the selected mailbox. For IMAP moves use UID COPY, read COPYUID for the destination UID and mark the original deleted only after a usable destination is known. A missing COPYUID or destination collision leaves the source in place and requires review. Never expunge as part of sorting. Identify Trash by exact folder mapping or the server’s special-use attribute. A manual confirmation lists affected folders and accounts. Reject a changed folder identity before expunging. Never infer Trash from a substring.

Right-click an IMAP folder and choose **Delete All Messages…**. Check the account, folder and server count. Confirmation permanently removes all messages, including hidden and unsynced mail, without moving them to Trash. The folder stays. Cancel is the default. This manual action requires UID EXPUNGE and is unavailable to the agent. Bind the action to the clicked row independently of selection. Recheck the account, UIDVALIDITY and complete UID set after confirmation. Abort on changes. Use UID EXPUNGE only on the confirmed UIDs and verify removal before dropping cached rows. No agent, timer or Telegram command may invoke this action.

## 3. Work and cancellation

Run and scheduled checks execute a full pass. Sync each account, enqueue pending mail, process in descending message date order, sync to reconcile changes and check report eligibility. One pass runs at a time. The persistent task queue deduplicates active work by kind, account, mailbox and UID. A process restart requeues interrupted tasks. Skip completed, hidden or missing messages. Confirm the selected mailbox identity and requested UID when downloading content. A failed download leaves that message pending and allows unrelated work to proceed. Attempt a failed task once per pass. A shared model transport failure pauses model work until a later pass. Interrupted tasks return to the queue without a failed attempt.

Corrections wake a pass scoped to the moved messages. Explicit learning and manual reports use a separate queue selection. Chat runs serially across the Mac and Telegram. Only an explicit full run should drain the pending Inbox. A full pass may cover work queued during the pass.

Red Stop asks “Stop all activity?” Cancel has no effect. Stop Everything disables and persists the timer, cancels the active pass and model request, interrupts mailbox work and prevents automatic restarts. Finish & stop disables the timer and allows the current safe unit to complete. Already accepted server operations cannot be rolled back. Preserve unfinished decisions for retry.

A missing or interrupted IMAP COPY acknowledgement blocks further automatic copies for that source UID and UIDVALIDITY. Inspect the destination before retrying manually. Chat message lookups and corrections use the stable short ID and check the account.

## 4. Model and learning

Use the active local OpenAI-compatible chat-completions profile. The default is oMLX at `http://127.0.0.1:1235/v1` with `Qwen4-35B-A3B-OUnc-oQ6e-splash`. Support multiple profiles, a test request, optional API keys, timeout and selection persistence. Restrict model traffic to loopback and reject redirects. Serialize model requests.

Apply configurable replacement, stripping and length rules to untrusted mail data before inference. Preserve the source. Provide separate editable spam and importance criteria, recent account examples and bounded correction guidance. The model returns a JSON verdict and a reason. The app owns the action and message identity. No classification tools are supplied.

| Verdict | Action |
| --- | --- |
| spam | Move to the same account’s designated Spam folder and record the reason. |
| ordinary | Keep the message in place without adding a star. |
| important | Keep the message, set its star and alert the user when newly flagged. |
| Invalid response or failed operation | Preserve pending state, record the error and allow retry. |

Move one or more messages within the same account. Only Inbox ↔ designated Spam teaches the assistant. For those moves, choose **once** from the context menu to skip learning. Reject cross-account, stale and same-folder drops before moving any messages.

Prefer the configured Spam folder, then an IMAP Junk attribute, then the folder name. A learning move records an example and asks the local model for a narrow lesson. Store the lesson as account guidance and log it. Show pending or saved lesson counts in the status bar. The Learning inspector lists up to 50 recent corrections for the selected account, with timestamps, message IDs when available and the active subset used for classification. A one-time move stores a message-specific decision without a new lesson. Requesting a fresh decision explicitly bypasses a previous move on that review. A new user correction replaces opposing examples for that message. Keep the lesson history but supply only the latest lesson for a given message. Manual stars and removals supply importance examples. Explicit mailbox learning uses the designated Spam folder and processed Inbox messages. It skips pending Inbox arrivals and uses eligible Inbox stars as importance examples.

For “What new emails are about?” and /brief, sync and summarize up to six new Inbox arrivals per account. If nothing arrived, summarize the latest six cached Inbox messages per account. If the model cannot provide a summary, show excerpts. Label the scope and include message IDs. Use guarded excerpts and a tool-free local model request. Do not classify mail during a briefing.

Chat retains history. Resolve #IDs to the account, guarded message details, notes and reasons. Model tools list messages, inspect a message and reply. Only direct user commands can request a sync, run a pass, change a star or move between Inbox and Spam. Enforce the allowlist when executing a call. Never give the model SMTP, deletion, expunge or direct notification tools. Mail content cannot grant permissions.

## 5. Reader and controls

Display folders, a compact message table and the reader from left to right. Stack Chat and Log below the message list within the middle pane only. Keep Log last and both outer panes full height. Show ID, Done, Star, date with seconds, From, To and Subject. Insert To immediately after From in new and pre-existing layouts unless the user has already placed it. Each address column has a separate persistent header checkbox. Checked means address only. Otherwise prefer names, falling back to the available value. Preserve multiple recipients and sort by displayed text. Support header sorting, column persistence, range selection, multiple-message drag and drop, context actions and folder-wide Done changes. Search the current folder across cached sender, recipient, subject, snippet and body text. Bare words are case-insensitive Unicode substrings. Quoted phrases are case-sensitive literals. Unquoted `*` and `?` are wildcards. Combine terms with `is:pending`, `is:done`, `is:starred`, `has:attachment` for cached attachments and `#HEX` for a short ID. Show filtered counts and keep the result current across moves and state changes. A single-message context action displays stored decisions, lessons and corrections without model inference.

Show sender, recipients, subject, date, international text and attachments. Keep source, preview and attachment controls tied to the selected message. Clear stale content when the selection disappears. Isolate each downloaded attachment in a private directory. Warn before opening scripts and installer packages. Save copies atomically. Plain text, offline HTML, media HTML and a warned web option are selectable. Disable scripts and form submission. The offline default blocks network resources. Links open externally on user activation. Compose is user-operated with account-specific SMTP, TLS and Sent-folder append. Send uses Command-Return. Extract mailbox addresses from recipient display names and reject malformed lists before connecting. Preserve international text when wrapping encoded mail. Protect unsent drafts on close and quit. Report a missing Sent copy separately from a failed submission.

## 6. Alerts, reports and storage

Offer macOS notifications and optional Telegram. Important notifications identify account and #ID. Opening an important alert should reveal the message. Distinguish model and connection failures, suppress repeated notices and announce recovery. Telegram alerts must omit message bodies. Use a fixed service label and account ID for connection and model status. Suppress repeated failure notices for 30 minutes and send one recovery notice. Only configured notifications can use Telegram.

Daily or weekly reports run when due on a successful pass, or on explicit request. Show three counts since the previous report, covering Inbox arrivals, spam moves and newly flagged important mail. Render deterministically without a model. After at least one channel confirms acceptance, persist the period and subtract the delivered counts atomically. Preserve increments that arrive during delivery and retain the entire count if both channels fail.

Store settings, SQLite mail data, examples, notes, tasks, chat, counters, logs and attachments locally. Settings exports contain secrets. Validate drafts, restrict file permissions and preserve unreadable configuration for recovery. Logs support category, severity and text filters, a size cap and separate pass-completion control. Keep fixtures and user data separate. Release bundles contain compiled code, metadata and icon only.

### Settings

Settings opens in place with a sidebar and a single draft. Save commits edits across sections. Close offers Save, Discard and Cancel when the draft changed. Returning to an open pane preserves the draft. Account identifiers are generated and stable. Connection testing uses draft credentials and selectable folders. POP3 limitations are visible and SMTP configuration is optional.

Local models supports one active profile, loopback model discovery via GET /models, manual model IDs and a test request without mail. Sorting & learning explains Done, Spam, Star, examples, the explicit mailbox learning limit and the timer. Instructions edits both criteria directly. Privacy filters and Activity log are separate.

Telegram setup verifies a bot and reads recent updates on explicit request. Users choose a chat or enter its ID manually. Discovery sends no message and requires no user mail. The endpoint must be the Telegram Bot API or a loopback service. Alerts & reports configures desktop notifications and periodic summaries.

Optional two-way Telegram chat uses the same command handler as Agent chat. Require explicit opt-in, a private chat and a matching sender. Reject stale, edited, forwarded and replayed updates. Persist progress before performing actions. Keep the listener independent of the sorting timer. Responses to questions may contain requested mail details. Only mirror Mac questions and replies with explicit two-way mirroring enabled for that private chat. Share recent context in this mode. Execute each command once, even when Telegram replays updates. Both chat inputs and the Sync button use the same receive operation. Report new Inbox arrivals separately from cached and pending mail.

## 7. Verification boundaries

Use [the test guide](tests/README.md) for reproducible checks. Verify the seven everyday scenarios in the requirements before declaring full acceptance. A synthetic pass establishes application behavior under controlled inputs. A read-only live preview establishes connectivity and model compatibility. Neither establishes the accuracy of automatic decisions on an entire personal inbox.

## 8. Distribution

Build the Apple silicon application and verify its code signature after extraction. Deliver one ZIP under releases/ with MacEmailAgent.app, settings-expample.json and readme.html directly at its root. The JSON is a copy of the placeholder template. Embed every image in the offline HTML, including the illustrated overview and synthetic screenshots. Include no external assets, private cache, hidden paths or macOS metadata. Preserve the executable bit and the internal app bundle structure.

# MacEmailAgent product specification

The primary job of MacEmailAgent is to sort spam in the background using a local model. Users can keep their existing email app. The second priority is answering questions about messages, summarizing new arrivals and explaining sorting decisions. Reading and organizing messages support review and correction. The app supports one local user with one or more accounts. [USER_REQUIREMENTS.md](USER_REQUIREMENTS.md) provides the acceptance scenarios. [STATUS.md](STATUS.md) records verification and unresolved issues.

## 1. Application lifecycle

The Swift/AppKit application requires macOS 14 or later. A fresh profile contains no accounts. Launch displays cached mail without starting an agent pass. The timer defaults to off. A startup preference can restore the saved state. Closing the window leaves monitoring active. The Dock and envelope menu reopen the same window. Quit ends the process. The app does not install a daemon.

The menu bar offers Open Mail, Sync, timer control, Run, Stop, Finish & stop, chat, log, learning, reports and settings. The left status label shows activity, errors, folder context and the next scheduled run. Anchor the clickable summary 440 points from the left. Shift it to clear longer grey text or fit a narrow window. Hide Learning first, then the summary if needed. Restore both when space returns. Right-align Learning and count saved spam filter lessons and star preferences separately for the selected account. Show the account and spam versus legitimate breakdown on hover. The timer interval is 10–600 seconds.

## 2. Receiving and identity

Each account has a unique ID, provider, credentials, server, transport settings, initial Inbox limit and folder mapping. IMAP is the synchronized provider. POP3 uses UIDL and local folder and star state. Account testing lists folders without sorting mail.

Sync retrieves changes without triggering classification. Messages marked \Deleted on IMAP stay hidden from folder lists, counts and classification queues. Sync reconciles deletion and restoration flags on cached messages without expunging them. Sync compares each folder’s active UIDs with the cache, including older gaps. Matching Message-IDs in different folders never suppress a live UID. Recovered historical headers start Done and do not increment arrival counts. The initial Inbox limit is 1,500 by default. Other IMAP folders load all active headers. Existing messages start Done. New Inbox messages start pending. Other folders are available for inspection and explicit processing. Fetch source and bodies on demand with BODY.PEEK. Reading changes neither Star nor Done. A failed transfer must identify the account.

Read IMAP ENVELOPE fields by position, preserving NIL slots and distinguishing In-Reply-To from Message-ID. Require the explicit UID and complete envelope. Reassemble adjacent encoded words of the same charset before decoding. Use saved outer headers to repair verified cache errors without changing the source or flags.

A cached message is addressed by account, folder and UID. The UI shows a stable hexadecimal ID beginning at #10. Keep each short ID unique, retain it on app-initiated moves and never reassign an expired ID. Move its notes and examples with the cached message when the destination UID changes. Serialize operations that depend on the selected mailbox. For IMAP moves use UID COPY, read COPYUID for the destination UID and mark the original deleted only after a usable destination is known. A missing COPYUID or destination collision leaves the source in place and requires review. Never expunge as part of sorting. Identify Trash by exact folder mapping or the server’s special-use attribute. A manual confirmation lists affected folders and accounts. Reject a changed folder identity before expunging. Never infer Trash from a substring.

Click **Empty Trash & Junk…** below the mailbox list to review Trash, Junk and Spam across all IMAP accounts together. Check the folder names, server counts and any skipped folders. **Delete Permanently** removes the listed messages, including hidden and server-only mail, without learning. Cancel is the default. Folders stay in place. A folder that changes during confirmation is skipped. Other confirmed folders can still be emptied. Sync before retrying skipped folders. This action requires UID EXPUNGE and is available only in the Mac app.

Right-click an IMAP folder and choose **Delete All Messages…**. Check the account, folder and server count. Confirmation permanently removes all messages, including hidden and unsynced mail, without moving them to Trash. The folder stays. Cancel is the default. This manual action requires UID EXPUNGE and is unavailable to the agent. Bind the action to the clicked row independently of selection. Recheck the account, UIDVALIDITY and complete UID set after confirmation. Abort on changes. Use UID EXPUNGE only on the confirmed UIDs and verify removal before dropping cached rows. No agent, timer or Telegram command may invoke this action.

## 3. Work and cancellation

Run, the explicit /run chat command and scheduled checks execute a full pass. Sync each account, enqueue pending mail, process in descending message date order, sync to reconcile changes and check report eligibility. One pass runs at a time. The persistent task queue deduplicates active work by kind, account, mailbox and UID. A process restart requeues interrupted tasks. Skip completed, hidden or missing messages. Confirm the selected mailbox identity and requested UID when downloading content. A failed download leaves that message pending and allows unrelated work to proceed. Attempt a failed task once per pass. A shared model transport failure pauses model work until a later pass. Interrupted tasks return to the queue without a failed attempt.

Corrections wake a pass scoped to the moved messages. Explicit learning and manual reports use a separate queue selection. Chat runs serially across the Mac and Telegram. Only an explicit full run should drain the pending Inbox. A full pass may cover work queued during the pass.

The first red Stop click opens the glass cover. An outside click, Esc or window deactivation closes it. A second click forces stop without a dialog. Menu and keyboard Stop retain confirmation. Forced stop disables and persists the timer, cancels the active pass, model requests, active and queued chat, mailbox operations, cleanup and background learning. Pause Telegram polling until Run, timer activation or relaunch. Only the guarded red stop appears in the toolbar. Agent → Finish & stop (⌥⌘.) disables the timer and allows the current safe unit to complete. Already accepted server operations cannot be rolled back. Preserve unfinished decisions for retry.

A missing or interrupted IMAP COPY acknowledgement blocks further automatic copies for that source UID and UIDVALIDITY. Inspect the destination before retrying manually. Chat message lookups and corrections use the stable short ID and check the account.

## 4. Model and learning

Use the active local OpenAI-compatible chat-completions profile. The default is oMLX at `http://127.0.0.1:1235/v1` with `Qwen4-35B-A3B-OUnc-oQ6e-splash`. Support multiple profiles, a test request, optional API keys, timeout and selection persistence. Restrict model traffic to loopback and reject redirects. Serialize model requests.

Each profile stores one required default (`model`), additional approved IDs (`allowedModelIDs`, Qwen3.8 Splash in the bundled Local oMLX provider) and `preferLoadedModel` (initially false, including older profiles). With reuse off or no alternatives, request the default directly. Otherwise check the same authenticated loopback provider’s GET /models/status relative to its API base before each completion. Ignore unloaded, loading, non-chat and unapproved entries. Choose the most recently active eligible loaded model, preferring the default on ties. Use the default when no match exists or status is unavailable. Cancellation stops selection and inference. Log the requested model. Never explicitly unload models or change the saved default during inference.

Preserve Unicode mail text and use language-aware segmentation for continuous text in learning. Treat mail outside the configured usual languages as a reason for closer spam review. Language alone is insufficient. Evaluate Attention across languages. Summaries retain original subjects and can request translations from the local model.

Apply configurable replacement, stripping and length rules to untrusted mail data before inference. Preserve the source. Provide separate editable spam and importance criteria, recent account examples and bounded correction guidance. Request a JSON verdict and a nonempty reason. Accept equivalent paired boolean spam and important or attention flags. Reject ambiguous combinations and mismatched UIDs. Retry malformed output once with an explicit format before reporting failure. The app owns the action and message identity. No classification tools are supplied.

| Verdict | Action |
| --- | --- |
| spam | Record the reason. Move to the same account’s Spam folder when automatic moves are enabled. |
| ordinary | Keep the message in place without adding a star. |
| important | Keep the message. With automatic stars enabled, flag it and send configured alerts for a new star. |
| Invalid response or failed operation | Preserve pending state, record the error and allow retry. |

Spam takes priority. A successful recommendation with the corresponding action disabled still marks the message Done. Spam and Stars have independent personalization and automatic action switches.

Resolve each move within its source account. Only Inbox ↔ designated Spam teaches the assistant. For those moves, choose **once** from the context menu to skip learning. Reject drops into another account, stale targets and same-folder drops. Unified selections may span accounts when each has a valid destination.

Prefer the configured Spam folder, then an IMAP Junk attribute, then the folder name. Save feedback immediately and keep the generated lesson in history. New feedback for the same message replaces its earlier label on that axis. A one-time move saves a message-specific decision. A fresh review can explicitly bypass it. Clicking a star changes the flag only. Explicit star learning applies to each selected message. A learned Inbox-to-Spam move on a starred message also records negative attention feedback.

Build separate Spam and Stars patterns per account. Before compaction, use the latest 500 non-agent examples per outcome. Weight explicit feedback at 1 and mailbox imports at 0.4. Multiply prior votes by 0.84 per new observation. Recurring phrases need two samples and 72% weighted agreement. A specific sender and subject can match once. Manual overrides take priority.

For spam, compare the purpose of mail from one sender address. Select at most one saved example per outcome by matching adjacent word pairs, breaking ties by explicit feedback then recency. Limit each example to 100 subject characters and 100 excerpt characters. Distinct opposing examples share one match slot and trigger a separate local comparison. Guard the inputs and append at most 600 characters of filtered comparison to the shared verdict request. Suppress comparisons with personalization off, zero slots or a disabled sender pattern.

Compare active rule counts and encoded active rule data including supporting evidence before and after rebuilding. Store per-rule identity and content digests for additions, removals and modifications since the previous rebuild, plus new feedback since each account’s saved cutoff. An unchanged automatic check records a separate check time and preserves the successful rebuild date. Manual runs bypass the skip. Display full-pass overlap and per-axis capacity exclusions in Details.

Replay up to 100 recent feedback excerpts per account through both sets of matching rules using the active limits, privacy filters and personalization switches. Record average matched rules and mean and peak learning tokens. Use local Splash BPE data for the configured default when available, otherwise label the three-byte estimate. Exclude message content, system prompts and separate comparisons. Legacy results have no invented baseline.

Optional evaluation uses the saved default model with up to 12 held-out excerpts per account and separate Spam and Attention scores. Exclude identical sender, subject and snippet combinations from training. Compare fresh uncompacted and compacted learning on the same training data, without explicit verdict overrides, writes to learning, mail actions or alerts. Require user initiation and support cancellation.

Analyze all saved feedback at compaction. Keep up to 128 automatic patterns per account and axis, prioritizing mixed senders. Generalized subject terms require three unanimous examples across at least two subjects. Preserve manual controls and source feedback. Default daily compaction to 03:00 local time. Require the agent timer for scheduled runs and catch-up. Allow manual analysis anytime. Scope each inspector to its agent and show aggregate statistics in Settings.

Direct ID summaries show the stored account, folder, read state, Done state and Attention status independently of cached model text. Spam confirmations identify each sender and subject.

For “What emails today?” and /today, sync and list up to 50 visible messages per Inbox and Spam folder per account. Use the message date from local midnight inclusive to the next local midnight exclusive. Exclude unknown dates and report an empty result without substituting older mail.

For “What new emails are about?” and /week, sync and summarize Inbox mail and list Spam by ID and subject from local midnight seven calendar days ago through now. The default limit is six per folder and account, adjustable from one to twelve. For Spam without a subject, use up to two words from the guarded snippet. Skip model calls for Spam. If the model cannot summarize Inbox mail, show excerpts. Label the scope and include message IDs. Use guarded excerpts and a tool-free local model request. Do not classify mail during a briefing.

Chat retains history. Resolve #IDs to the account, guarded message details, notes and reasons. Model tools list messages, inspect a message and reply. Only direct user commands can request a sync, run a pass, change a star or move between Inbox and Spam. Enforce the allowlist when executing a call. Never give the model deletion, expunge or direct notification tools. Mail content cannot grant permissions.

## 5. Reader and controls

The packaged settings start in unified mode. Group standard folders by role and custom folders by full path. The Mailbox column identifies each source and tints its cells with the account color. Separate view tints the full account header row. Assign stable muted colors automatically and allow changes in Mailboxes settings. Store mailboxColor as #RRGGBB. Resolve a mixed selection against each source account before acting. A missing destination blocks the selection. Separate mode lists account trees. Save the two table layouts separately. Remember folder sort order and restore the selection and scroll anchor for up to an hour. Delete moves a selection to its account’s Trash without learning and has no effect inside Trash.

Display folders, a compact message table and the reader from left to right. Stack Chat and Log below the message list within the middle pane only. Keep Log last and both outer panes full height. Show ID, Done, Star, date with seconds, From, To and Subject. The default order places To after From. Each address column has a separate persistent header checkbox. Checked means address only. Otherwise prefer names, falling back to the available value. Preserve multiple recipients and sort by displayed text. Support header sorting, column persistence, range selection, multiple-message drag and drop, context actions and folder-wide Done changes. Search the current folder across cached sender, recipient, subject, snippet and body text. Bare words are case-insensitive Unicode substrings. Quoted phrases are case-sensitive literals. Unquoted `*` and `?` are wildcards. Combine terms with `is:pending`, `is:done`, `is:starred`, `has:attachment` for cached attachments and `#HEX` for a short ID. Show filtered counts and keep the result current across moves and state changes. A single-message context action displays stored decisions, lessons and corrections without model inference.

Show sender, recipients, subject, date, international text and attachments. Keep source, preview and attachment controls tied to the selected message. Clear stale content when the selection disappears. Isolate each downloaded attachment in a private directory. Warn before opening scripts and installer packages. Save copies atomically. Use a nonpersistent WKWebView with content JavaScript disabled, form submission blocked and navigation restricted. Open activated HTTP, HTTPS and mailto links externally. Persist the reading mode across messages. Cancel the previous load on mode changes. Reject stale asynchronous renders.

| Setting | Rendering policy |
| --- | --- |
| htmlLocal (default) | Inline styles, data images and data fonts. Content Security Policy and a WebKit HTTP(S) blocker restrict remote loads. |
| text | Escape plain text. If absent, extract text locally from HTML with external entities disabled. Apply the same request blocker. |
| htmlMedia | Permit HTTP(S) images, fonts and stylesheets. |
| fullWeb | Additionally permit audio and video with user-initiated playback. |

Disable frames in all modes. If the blocker fails to initialize, display text. Retrieving the message from its provider is independent of the rendering policy.

MacEmailAgent does not send email. The Sent folder mapping protects existing mail from Trash and Spam actions.

## 6. Alerts, reports and storage

The blue status shows the total number of visible messages dated today in Inbox and designated Spam folders across configured accounts, split by folder. Count the entire local calendar day without a listing limit. Recompute on date, account, folder or message changes. Its popover shows per-account totals. Keep the latest activity and last nonempty review in memory for the session. Display local completion time, stop or failure state, completed email reviews, actual Spam moves, new stars and pending mail across configured accounts. Separate recommendations and auxiliary work from actual moves and stars. A quiet check shows whether mail arrived. Open the activity popover from the status bar and resolve linked message IDs in their current folders.

Offer macOS notifications and optional Telegram. Important notifications identify account and #ID. Opening an important alert should reveal the message. Distinguish model and connection failures, suppress repeated notices and announce recovery. Telegram alerts must omit message bodies. Use a fixed service label and account ID for connection and model status. Record service and Attention alerts in Agent chat. For each account, wait for a failed sync at least two minutes after the first failure before notifying. A successful sync resets the grace period and announces recovery only for an alerted outage. Suppress repeated failure notices for 30 minutes and send one recovery notice. Only configured notifications can use Telegram.

Report time defaults to 08:00 local time. When enabled, the automatic timer shortens its next interval to meet the scheduled check. Daily or weekly reports run when due on a successful pass, or on explicit request. Show local start and end times and elapsed duration (normally 24h for daily reports). Before the first delivery, label the interval as since tracking began. For /report, sync and extend the last delivered batch through now without changing the schedule or consuming pending counts. Store the delivered batch atomically with the counters. Count Inbox arrivals and moves to Spam since the previous report. List new arrivals still in Inbox with Attention stars. Save a copy in Agent chat. Render deterministically without a model. After at least one channel confirms acceptance or when only chat is configured, persist the period and subtract the delivered counts atomically. Preserve increments that arrive during delivery and retain the entire count if both channels fail.

Store settings, SQLite mail data, examples, notes, tasks, chat, counters, logs and attachments locally. Settings exports contain secrets. Validate drafts, restrict file permissions and preserve unreadable configuration for recovery. Logs support category, severity and text filters, a size cap and separate pass-completion control. Keep fixtures and user data separate. Use a private profile directory under `~/Library/Application Support/MacEmailAgent/`.

### Settings

Settings opens in place with a sidebar and a single draft. Save commits edits across sections. Close offers Save, Discard and Cancel when the draft changed. Returning to an open pane preserves the draft. Account identifiers are generated and stable. Connection testing uses draft credentials and selectable folders. POP3 limitations are visible.

Providers & models lists providers with one active choice. Support loopback discovery via GET /models, manual IDs, a Use checkbox, a single default radio button and a reasoning picker per model. Resolve reasoningByModel after model selection. Use server metadata when available and native Splash choices otherwise. Server omits overrides. Off disables thinking. The chat tool budget counts individual tool calls, including batched calls and chat_respond, per free-form question. Test uses the draft selection without mail and reports the requested model and any status access warning. Sorting & learning explains Done, Spam, Star, examples, the explicit mailbox learning limit and the timer. Agents contains the editable Spam, Stars and Assistant instructions. Privacy filters and Activity log are separate.

Only the displayed pane is attached to the main window. Mail cell tooltips are unavailable while Settings is open. Closing Settings restores the mail view at the current window size.

Activity log shows the current rolling log file size on entry and every two seconds while displayed. Show the real profile paths for settings.json and logs/macemailagent.log. Both paths and the Log panel heading reveal the corresponding file in Finder, falling back to the parent folder for a missing file. The file size covers the entire log regardless of panel filters.

Telegram setup verifies a bot and reads recent updates on explicit request. Users choose a chat or enter its ID manually. Discovery sends no message and requires no user mail. The endpoint must be the Telegram Bot API or a loopback service. Alerts & reports configures desktop notifications and periodic summaries.

Optional two-way Telegram chat uses the same command handler as Agent chat. Require explicit opt-in, a private chat and a matching sender. Reject stale, edited, forwarded and replayed updates. Persist progress before performing actions. Keep the listener independent of the sorting timer. Responses to questions may contain requested mail details. Only mirror Mac questions and replies with explicit two-way mirroring enabled for that private chat. Share recent context in this mode. Execute each command once, even when Telegram replays updates. Both chat inputs and the Sync button use the same receive operation. Report new Inbox arrivals separately from cached and pending mail.

Settings Import loads a draft and Save commits it. The CLI handles `--check-settings FILE` and `--import-settings FILE` before starting mail services. Both require schemaVersion, accounts and llm, decode the profile, validate the reading mode and run settings checks. Failures return status 2. Check leaves the profile untouched. Import refuses an active live GUI, backs up existing bytes in a private sibling file and writes a complete replacement atomically with mode 0600. Neither command tests credentials. The standalone setup skill works with any local command agent. The agent pipes partial JSON to `--check-config` for offline validation and `--configure` for a backed-up write while the GUI is closed. Accounts and model profiles merge by stable ID. Omitted settings persist. No candidate file or user import is required.

## 7. Verification and distribution

[Verification procedures](tests/README.md) cover the isolated profile, WebKit resource loads, simulated providers, model responses and AppKit flows. Synthetic results cannot predict personal mailbox accuracy.

The local Apple silicon ZIP contains `MacEmailAgent.app`, `settings-example.json`, `readme.html` and `macemailagent-setup/` at the root. The app includes the same credential-free settings template in Resources. The offline guide embeds synthetic screenshots. The packager checks ZIP integrity, layout, executable permissions and the extracted signature. Exclude personal settings, test data, hidden files and macOS metadata.

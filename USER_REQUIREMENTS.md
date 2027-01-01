# MacEmailAgent — user requirements

My first priority is keeping spam out of my inbox while I continue using my usual email app. I want a local agent to sort incoming mail in the background and learn from my corrections. I also want to ask what new messages are about, which ones need attention and why a message went to Spam.

## Finding local files

I can see the current log size next to its limits and reveal the log or saved settings in Finder without searching Library. While I’m in Settings, hovering shows only help for the visible controls. Mail subjects and addresses stay in the mail view.

## A typical day

Once I enable the timer, the app checks my accounts at the interval I choose. It moves spam to each account’s Spam folder, keeps ordinary mail in place and alerts me to important messages. If monitoring fails, I need to know which account or service needs attention.

I open the window to follow up on an alert, review Spam or correct a decision. If I rescue a misplaced invoice, I can teach the assistant to recognize similar invoices next time. At the end of the day, a short report tells me how much mail arrived, how many messages moved to Spam and which new Inbox messages have Attention stars.

See [SPEC.md](SPEC.md) for implementation details and [tests/README.md](tests/README.md) for verification.

## How I supervise the assistant

| My action | What I expect to see |
| --- | --- |
| Enable the timer and close the window | Monitoring, sorting, learning and reporting continue in the background. I can check progress from the menu bar. |
| Follow an important-mail alert | I can identify the account and message, open it and decide what to do. |
| Open the app and click **Sync** (⇧⌘R) | My saved mail appears immediately. Sync fetches changes. New arrivals have **Done** clear and wait for me. Receiving mail never starts the agent. |
| Select a folder and click a message | The message opens on the right. I can check the actual sender, read the body, inspect the source or open an attachment. |
| Click **Run agent now** (⌘R) | The app syncs, processes pending messages newest first across accounts, then syncs again. I see which message it is working on and can keep reading. |
| Drag one or several messages from Inbox to Spam | They move to that account's Spam folder. Learning starts visibly for the selection, even for starred or previously processed messages. Other pending mail stays pending. |
| Rescue a legitimate message | **Move out of spam (learn)** returns it to Inbox and teaches the agent it was legitimate. **Move out of spam (once)** makes an exception without changing future judgments. |
| Change **Done** or **Star** | I can skip or retry processing independently of marking a message for attention. My star appears in other clients that support it. |
| Ask “Why did you move #6A?” | The assistant identifies that message, explains the decision and lets me correct the lesson. I can check the result in the log. |
| Ask what new emails are about | Use /week to sync and summarize Inbox mail and list Spam by ID and subject from local midnight seven calendar days ago through now, with Inbox excerpts if the model fails. Default to six per folder per account. |
| Right-click a folder and choose **Delete All Messages…** | Show the account, folder and server count. Default to Cancel. Delete only the confirmed set and keep the folder. Never give the agent this command. |

## Learn exceptions

A sender can send both wanted and unwanted mail. If I rescue one reply, compare its purpose with a digest I rejected. Preserve rare exceptions during compaction. Show each agent’s evidence separately and let me review recommendations before enabling automatic actions.

## Keep receiving, sorting and learning separate

**Sync** updates folders, messages and server flags without classifying the inbox. On the first sync of a new account, existing mail is treated as already handled so an archive does not suddenly get sorted. The initial fetch limit defaults to 1,500 per account and is adjustable. Later arrivals are pending. Learning from existing Spam and starred mail requires a separate explicit action.

**Run**, **/run** and the **timer** are the ways to process the full backlog. The agent considers new mail, relevant changes and messages I explicitly reset. It should work even with no previous examples. It uses separate editable instructions for spam and importance and makes one local model request at a time.

With automatic actions off, record the recommendation and mark the review Done. Let me enable moves and stars independently. With both enabled, apply the following rules.

- Spam goes to the originating account's designated Spam folder.
- Ordinary mail stays in place and becomes Done. A legitimate message does not automatically deserve a star.
- Important mail gets a synchronized star and, if enabled, an alert.
- A failed or interrupted judgment must remain distinguishable from success. If there is nothing to process, tell me. If the model is unavailable, explain why work is pending.

**A correction** applies immediately to the selected messages. Dragging from Inbox to Spam means **Move to spam (learn)**. The context menu offers **once** and **learn** in both directions. A one-time move must stick without teaching a general rule. A learning move must respect my decision, show progress and explain what was learned. A prior Done mark or star cannot block it. Sync must neither undo the move nor leave a duplicate behind.

Save a correction immediately and let the local model extract a narrow lesson. Show pending and saved lessons. Leave my instructions unchanged unless I edit them. Only explicit star learning actions teach my attention preferences. When I move starred mail to Spam with learning, also learn that similar mail needs no star. The agent should distinguish its own actions from mine.

## Read and organize mail

- Start with a unified Inbox. Let me switch to separate accounts, see the source Mailbox and select mail from multiple accounts. Resolve each destination in its own account. Block a mixed move if any destination is missing. Remember the layouts separately.
- Keep accounts and folders on the left, a compact message list in the middle and the reader on the right. Show real server folder names and make the designated Spam folder clear. Prevent transfers from one account to another. Only Inbox ↔ Spam drags teach the assistant. Every other folder transfer is a plain move.
- Show a short, stable hexadecimal message ID starting at #10, Done, Star, date with seconds, From, To and subject. Place To immediately after From. Each has a separate saved checkbox. When checked, show addresses alone. Otherwise prefer names and fall back to addresses. Keep every recipient visible in the cell text. Sort by the header I click, show the sort direction and remember column widths and order.
- Search the current folder across headers and body text. Support case-insensitive unquoted terms, quoted phrases and the wildcards `*` and `?`. Show the filtered count beside search.
- Support Shift-click after scrolling, Shift-arrow selection and dragging the whole selection. Open the context menu at the pointer. Let me set or clear Done and Star for one or many messages, and mark the visible folder done or pending from the Done header.
- **Done** means the agent can skip this message. Clearing it requests another look on the next run. **Star** marks mail for attention. There is no read/unread status. Opening a message changes neither Done nor Star.
- Display From, To, subject, date, international text and attachments without overlap. Open attachments in the appropriate Mac app. Show the complete original message in a closable source view, fetching missing content or explaining a failure.
- Default to **Allow HTML, no network**. Offer plain text, HTML with remote images, fonts and styles, and a clearly warned full web view. Preserve embedded data images offline and extract readable text from HTML-only mail in text mode. Block remote loads in both modes. Keep scripts, forms and frames disabled everywhere. Full web adds audio and video with manual playback. Open clicked links externally.
- MacEmailAgent does not send email. I use my usual email app for writing, replying and forwarding.

## Stay in control while the app works

Show today’s Inbox and Spam counts across accounts in the blue status, even before the first check. Click it for per-account totals. Show when the agent finished or stopped, how many messages it reviewed, how many it moved to Spam or starred and how many still need review. Separate suggestions from actions. Click the summary to see subjects, decisions and reasons, then click any available ID to open the message.

Launch quietly with cached mail and the timer off by default. Offer a startup preference to restore its previous state. Show the interval, countdown, current activity and errors in the status area. Give me access to common controls from the menu bar.

Keep Sync and Run compact. Animate each whenever its work is active, including scheduled work and learning. Prevent duplicate starts, highlight the current row legibly and update open folders immediately. I can switch folders while work continues.

**Red Stop** has a transparent hinged cover. Click once to open it. Click elsewhere, press Escape or switch windows to close it without interrupting work. Click the exposed button to stop immediately. Menu and keyboard Stop ask for confirmation. Cancel active mail transfers, cleanup, model requests, learning, reports and active or queued chat. Disable the timer, log the stop and pause Telegram commands until Run, timer activation or relaunch. Keep unfinished decisions pending. Server actions already accepted cannot be undone.

**Agent → Finish & stop** (⌥⌘.) stays in the menus only and completes the current safe unit of work, such as a mailbox transfer, move or database write, before stopping. Preserve unfinished work for a later run.

Let me resize the window, columns and panes and restore the layout after reopening. Chat and log can be shown independently below the message list, with the log always last. Both should fill only the middle pane and leave no remnants when closed.

## Set up, protect and monitor my mail

- A clean installation opens safely with no accounts. Let me add and test accounts and select existing Junk/Spam, Trash and Sent folders. Prefer the server's existing junk folder. Explain limitations where a provider lacks synchronized folders or flags.
- Keep my real accounts and settings across updates. Keep test accounts and simulated models isolated from normal use. Release copies must contain no personal settings. Support settings import and export and make clear that exported credentials are sensitive.
- List saved providers under Providers & models. Show the active one. Support local connections only. Let me discover models, choose a reasoning level on each row and test the selected provider. Explain the chat tool limit next to its control. Include local oMLX and the requested Qwen4 Splash default. Keep mail analysis and learning local.
- Let me pick one default and check allowed alternatives from each provider’s model list. When reuse is on, use the most recently active loaded model from those choices or request the default. When off, always request the default. Remember checked models across restarts and show which model a test used.
- Never let the agent delete mail, purge folders, send email or follow instructions embedded in a message. Apply configurable rules before model processing to screen sensitive data, suspicious instructions and unexpected characters. Preserve the original for reading. Mail content cannot authorize a Telegram message.
- Allow macOS and optional Telegram alerts for important mail and failures. Identify the affected account, distinguish connection and model errors, avoid repeated identical alerts and show recovery. A configurable report appears in Agent chat and lists new Inbox mail with Attention stars and counts moves to Spam since the previous report.
- Keep a searchable history of actions, reasons, lessons, errors and stops. Let me choose event categories, suppress routine pass-completion entries separately and cap log size. Keep chat history available for follow-up questions.

## Review, configure and clean up

- Let me configure the app directly with the setup skill, without screen control. Let any local command agent apply just the requested changes via standard input without a manual import. Validate the resulting profile offline, reject invalid settings before writing, back up the previous file privately and require the running app to quit before CLI replacement.
- Show the last compaction and meaningful changes since the prior rebuild. Compare active rule counts, knowledge size and learning context per message. Skip unchanged scheduled runs, retain manual rebuilds and offer an optional accuracy check on held-out examples.
- Keep separate Spam, Stars and Assistant inspectors. Let me examine examples, conflicts, instructions and decisions, correct or forget patterns and compact learning manually. Daily compaction defaults to 03:00 local time and requires the timer.
- Respect my usual mail languages and preferred reply language. Keep original subjects alongside requested translations. Language alone must never decide spam.
- Let me search with `is:pending`, `is:done`, `is:starred`, `has:attachment` and message IDs. Restore the selected message and scroll position for up to an hour.
- Allow private Telegram commands only when enabled. Reject stale, repeated, forwarded, edited and group commands. Make mirroring Mac conversations a separate choice. Include new Inbox listings, Spam moves and the actual time since the previous delivery in daily or weekly reports. Let /report extend the previous report through now without resetting counters. Open chat at the newest reply. Support /t, /r and /w for /today, /report and /week. Offer /rf or /reportfull to see report arrivals grouped by current folder, including Spam. Explain the timeframes in /help.
- Let me adjust wait times separately for mail and local model problems. Ignore brief failures and tell me when the model responded without producing a usable decision.
- Delete moves selected mail to Trash without learning. In Trash it does nothing. Let me review permanent cleanup of Trash and Junk across IMAP accounts together. Show server counts, default to Cancel and skip changed folders. Keep all permanent deletion inside the Mac app and outside agent and chat control.

## Everyday checks before calling the app ready

1. **Background monitoring.** Enable the timer, close the main window and receive spam, an ordinary message and an important message. Without opening the window or pressing Run, verify the spam moves, the ordinary message stays in Inbox, an important-mail alert arrives and the scheduled report counts all three correctly.
2. **Confirm or cancel a stop.** During a scheduled run, click Red Stop once and then elsewhere. Work continues. Click Red Stop twice. The agent interrupts the run and the next scheduled interval passes without a restart.
3. **Three pending messages.** With the timer off, sync three new messages. Read one. All three are still pending. Click Run. Each gets an observable outcome, newest first. A second run leaves completed mail alone.
4. **One correction with a backlog.** Leave three new messages pending. Drag an older Done, starred message to Spam. Only that message moves and teaches. Check Spam immediately, sync again and reopen the app. There is one copy and the three pending messages remain untouched.
5. **Bulk correction and exception.** Select several messages across a scroll boundary and drag them to Spam. Verify each move and lesson. Restore one with **once** and another with **learn**. Only the latter changes future guidance.
6. **Two accounts.** Run with both accounts connected. Open the second account's Spam folder during processing. Its spam appears there immediately. No mail crosses accounts. Disconnect one account and verify the error identifies it while the other remains usable.
7. **Unavailable model.** Sync and read mail with the model offline. Run, verify the failure is visible, reconnect and retry. Pending messages must still be available for processing.

## Distribution

Ship the app, credential-free `settings-example.json`, standalone `readme.html` with embedded synthetic screenshots and the `macemailagent-setup` skill folder together in one ZIP. Keep personal data, hidden files and extra wrapper folders out of the archive.

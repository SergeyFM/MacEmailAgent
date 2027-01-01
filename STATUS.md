# MacEmailAgent development history

## 0.42.23

Agent chat opens at the latest message. Added /t, /r, /w and detailed report listings via /rf or /reportfull. Mail sync and model processing have independent alert delays and clearer reasons.

## 0.42.22

Published guide refresh for the changes since 0.42.9. Six demo screenshots, an annotated unified inbox and a comparison of chat time windows also ship in the offline guide.

## 0.42.21

Activity log shows live file size and Finder links to the log and settings. The log panel also reveals the file.

## 0.42.20

Switching to Settings detaches the mail pane so message tooltips cannot appear over settings controls.

## 0.42.10–0.42.19

Codex work between public releases clarified report windows and chat commands, removed the black toolbar stop while keeping the menu action, redesigned provider and model selection, and added learning compaction history, knowledge size, prompt token estimates and accuracy evaluation.

## 0.42.9

The blue status counts today’s mail across all accounts. Click for per-account Inbox and Spam totals and recent agent decisions.

## 0.42.8

The activity link stays in place as the countdown changes. Narrow windows hide Learning first and then the activity link, keeping the grey status visible.

## 0.42.7

The grey status sits on the left beside the clickable activity summary. Learning shows separate spam filter and star lesson counts on the right. Hover for the account and a breakdown of the saved feedback.

## 0.42.6

The status bar shows timestamped email outcomes. Click the summary for subjects, decisions, reasons and links to the messages. Quiet checks keep the last review accessible during the session.

## 0.42.5

The red toolbar button has a hinged glass cover. Click twice to force stop. Forced stop also interrupts queued chat, mailbox cleanup, star changes and setup requests, and pauses Telegram polling.

## 0.42.4

The reading pane keeps scrolling mail below the mode selector even without attachments. The subject and address block retain a 22 px horizontal inset when messages reset page padding.

## 0.42.3

Per-account colors highlight mailbox headers in separate view and Mailbox cells in unified view. Choose a custom color in Mailboxes settings.

## 0.42.2

Spam confirmations include the sender and subject. Message IDs show the folder and current stored status. Alerts & reports has a local time picker with an 8 AM default. The timer checks at the scheduled time.

## 0.42.1

Agent chat records connection, local model and Attention alerts. Mail outages require a second failed check at least two minutes after the first failure. Brief outages recover silently.

## 0.42.0

Direct agent setup accepts partial changes over standard input, including accounts and model profiles by ID. The guide opens with an annotated mailbox and the setup instructions work as a standalone Markdown file.

## 0.41.1

Agent chat and Telegram recognize “what emails today” and /today. They filter Inbox and Spam by the message date in the Mac’s time zone and report an empty day explicitly.

## 0.41.0 · 28 December 2026

Local release prepared with Codex. The configuration skill applies JSON through the app executable. Offline validation precedes replacement, and an existing profile gets a private backup. The offline manual shows unified mail, separate accounts, model settings and agent controls using fictional mail.

The signed build passed initialization, 262 smoke checks, the isolated CLI import and backup test, and the two-account unified mailbox suite. The WebKit fixture checked remote resource requests independently of markup filtering. These tests use synthetic mail. They do not measure personal mailbox accuracy or verify live Telegram delivery.

## Development tools and recovered milestones

Hermes Agent session records identify the exact local models used for the early releases. The first long MacEmailAgent session began on 13 December and used Qwen4-35B-A3B-OUnc-oQ6e-splash. It records the work through 0.25.4. Sergey later reports that Qwen4 began to struggle, so he switched to Qwen3.8-27B-U-ORtr-8bit-splash. Hermes session records confirm that model for 0.25.5 on 23 December and 0.25.6–0.25.7 on 24 December.

Sergey says the next development handoff was to Codex with Astra. The first local Git commit present here is 0.29.0, dated 27 December. The checked Hermes records contain no release entries for 0.26.0–0.28.0 and the local releases folder has no archives for those versions, so the history below records a gap instead of attributing work to them. Codex/Astra is the maintainer’s attribution for the later phase. One original 0.35.4 release note names GPT-6 in OpenAI Codex desktop. Local evidence does not establish a model ID for each Codex release.

| Date | Versions | Harness and development model | Recorded milestones |
| --- | --- | --- | --- |
| 13 Dec | 0.1.0–0.2.0 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Started the AppKit skeleton and settings. The first complete release added a three-pane mail client and agent, tested against local stubs with 29 smoke checks. |
| 13–14 Dec | 0.3.0–0.5.1 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Added the app icon, confirmed deletion and SMTP sending with a compose window and agent tool. Sending was later removed from the product. |
| 14 Dec | 0.6.0–0.10.0 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Added OAuth2, daily and weekly reports, an IMAP/POP3 provider layer, attachment previews and signed local builds. |
| 14 Dec | 0.11.0–0.14.8 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Reworked settings and panels, placed Chat and Log under the message list, added grouped account mailboxes and refined divider, resize and timer status behavior. |
| 15 Dec | 0.15.0–0.18.0 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Added stable hexadecimal message IDs, search, source view, persistent columns, clickable stars, per-account Spam destinations, sorting and guardrails for untrusted mail text. |
| 17–18 Dec | 0.19.0–0.21.0 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Improved live reading, MIME and Unicode handling, source and attachment controls, HTML view modes, recipient columns and staged builds. |
| 18–19 Dec | 0.22.0–0.25.0 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Added account and model profiles, Receive now, stop controls, message-table improvements and fixes for menus, selection and drag and drop. |
| 19–22 Dec | 0.25.1–0.25.4 | Hermes Agent · Qwen4-35B-A3B-OUnc-oQ6e-splash | Fixed context-menu placement, dragging, toolbar feedback, POP3 sync, move handling and processing order. Hermes reports include repeated smoke and AppKit test runs. |
| 23 Dec | 0.25.5 | Hermes Agent · Qwen3.8-27B-U-ORtr-8bit-splash | Standardized Sync and Run toolbar buttons and their animation, fixed a live-update reload loop, and made Qwen 3.8 the default app model. Hermes records show 101 smoke checks and 64 AppKit checks passing. |
| 24 Dec | 0.25.6–0.25.7 | Hermes Agent · Qwen3.8-27B-U-ORtr-8bit-splash | In 0.25.6, fixed multi-literal IMAP source retrieval and made user Spam moves record learning and wake processing. In 0.25.7, Sync was verified to leave new mail pending, Run processed it, and a manual Spam move reprocessed only that message while leaving the backlog pending. Hermes reports show 112 smoke checks and 74 AppKit checks for 0.25.6, then 112 smoke checks and 93 AppKit checks for 0.25.7. The 0.25.7 real-model check logged eight chat-completion requests to local Qwen3.8-27B-U-ORtr-8bit-splash. |
| 25–26 Dec | No release entry found for 0.26.0–0.28.0 | No attribution available | The available Hermes records and local release archives do not establish shipped versions in this range. |
| 27–28 Dec | 0.29.0–0.41.0 | Codex desktop · Astra per maintainer | Continued with the release entries below. The per-release Codex model is not fully recoverable from local records. |

Version ranges above summarize releases. Patch entries in a range share a row when the available Hermes notes describe them as one development phase.

## 0.40.1

Added an independent WebKit request blocker for offline HTML and text, retained data images and inline styles, extracted text from HTML-only mail and differentiated full web playback from HTML with remote pictures. Scripts remain disabled. Local rendering tests recorded no HTTP requests in either offline mode, including after switching from a remote mode.

## 0.40.0

Unified mailboxes group standard folders across accounts and preserve each destination’s account. Fresh installations use portable settings with an empty account list. The local archive includes the setup skill. The two-account test covers localized folders, overlapping UIDs, mixed selections and POP3 filing.

## 0.38.0

Manual Trash, Junk and Spam cleanup across IMAP accounts with one server-count preview and confirmation. Each folder is rechecked before deleting its confirmed messages. Changed folders are skipped.

262 smoke checks and 115 AppKit checks passed using local fixtures.

## 0.37.1

Local release with a single header click handler, localized sorting for displayed text and first-row visibility after sorting. Switching to From, To or Subject starts ascending. Folder-specific order is retained.

255 smoke checks and 114 AppKit checks passed.

## 0.37.0

Local release with multilingual filtering, language preferences, translated summaries, improved word boundaries for learning and compact chat date bands. The configured local model translated a Japanese payment notice excerpt and retained its conditional wording.

255 smoke checks and 108 AppKit checks passed. The Apple silicon app is ad-hoc signed and has not been notarized.

## 0.36.0

Local release with chat date dividers, direct mail summaries, Telegram ID commands, batch spam corrections and seven-day Inbox and Spam briefings. Reports include new Inbox listings, Attention stars and spam move counts in Agent chat.

249 smoke checks and 106 AppKit checks passed with local fixtures. Live Telegram delivery was not tested. The Apple silicon app is ad-hoc signed and has not been notarized.

## 0.35.4

The original release note identifies GPT-6 in OpenAI Codex desktop.

This maintenance release fixes IMAP field mapping, folded IDs, split UTF-8 words and alternate local model verdicts. A startup migration repairs supported discrepancies using cached source. A separate read-only comparison against live IMAP headers verified the parser during development. The release does not perform that full server audit on startup.

240 smoke checks and 102 AppKit checks passed. The Apple silicon app is ad-hoc signed and has not been notarized.

## 0.35.0

Spam reviews compare message purposes within one account and sender address. Distinct opposing examples trigger an additional local comparison before the shared verdict. Mixed senders receive priority during compaction.

### Release verification

216 smoke checks and 102 AppKit checks passed with synthetic fixtures. A separate local Qwen3.8 27B run classified all four synthetic probes as expected after compaction with 30 rejected messages for one kept message per sender. This small test does not estimate mailbox accuracy. No live mailbox audit was run. The Apple silicon ZIP includes the ad-hoc signed app, settings template and standalone guide. The app is not notarized.

## 0.34.0

Each inspector is limited to the selected agent. The email context menu retains the full combined prompt preview. Settings → Agents shows cross-account feedback, usable patterns, mixed evidence, manual corrections, Assistant chat activity and live prompt sizes.

## 0.33.0

Automatic compaction and catch-up require both the agent timer and daily compaction. Turning off either cancels scheduled work. Manual compaction stays available.

## 0.32.0

Separate Inspect buttons open the Spam, Stars and Assistant views. On-demand analysis and daily compaction at 03:00 local time use the same local feedback pipeline. Each account keeps up to 128 automatic patterns per sorting agent at compaction. Recent corrections and user overrides are applied separately. The current snapshot replaces its predecessor. Source examples and history remain available for review. The inspector includes archived conflicts.

## 0.31.0

The agent inspector shows searchable, account-specific patterns, mixed evidence, source examples, decision history and the current classification prompt. Disable and correction overrides persist in the local database. Forget records a per-pattern example cutoff so future feedback can teach that feature again. No historical prompts are reconstructed.

## 0.30.0

Settings → Agents separates Spam, Stars and Assistant controls. Spam and Stars use a shared local verdict with independent personalization and automatic actions. Turning off an automatic action records the recommendation and completes the review. Assistant preferences apply to chat and Inbox briefings.

The learning index rebuilds on demand after new feedback. It uses the latest 500 non-agent examples per account and outcome. Each sender, normalized sender and subject combination, or adjacent word pair contributes once per message. Earlier observations of a feature retain 84% of their weight after each new observation. Explicit corrections have weight 1 and mailbox seeding has weight 0.4. A pattern needs 72% weighted agreement across at least two observations, except a specific sender and subject combination can match immediately. These are engineering defaults, without calibration against personal mail. Decision history shows the evidence supplied to the model. The correction log remains available under Learning.

Delete in the message list moves selected mail to the configured Trash without feedback. Inside Trash the shortcut does nothing. Folder sorting persists independently. The selected message and vertical scroll anchor expire an hour after the last position change.

The red square requests a forced stop. The gray square finishes the current task first. A soft fill and a flowing multicolor outline visible even on selected rows follow the email being processed without moving the selection. Reduce Motion keeps the edge still.

MacEmailAgent does not send email. The New Message window and outgoing email settings were removed.

## 0.29.0

The Apple silicon build includes independent address switches for From and To, existing-layout migration and standard IMAP recipient parsing. The guide uses a synthetic profile. The release script packages an ad-hoc signed application, an example configuration and the offline guide.

## 0.29.0 release verification

196 smoke checks and 39 AppKit checks passed. Coverage includes confirmation and cancellation in a mock folder, ordinary moves, cross-account rejection, Inbox summaries, recipient text and saved column preferences. The model picker used a local oMLX list. The guide captures use fictional mail. No destructive operation was tested on a live mailbox.

The extracted ZIP passed signature verification. The build is not notarized. The complete interactive desktop suite and the optional live mailbox audits were not run for this release. See [the verification guide](tests/README.md).

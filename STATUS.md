# MacEmailAgent 0.38.0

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

Developer · GPT-6 using OpenAI Codex desktop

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

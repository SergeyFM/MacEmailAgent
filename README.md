# MacEmailAgent

**MacEmailAgent sorts spam in the background on your Mac.** A local AI model checks incoming mail, moves spam to each account’s Spam folder and learns from your corrections.

**MacEmailAgent does not send email.** Use your usual email app to write, reply or forward.

You can also **ask the agent about your email**. Try “What are my new emails about?” for a short briefing, or “Why did you move #6A?” to review a specific decision.

![Illustrated tour of the timer, spam learning, email summaries and private reading](img/guide/overview.png)

## Unified mailboxes

Use the tray icons below Mailboxes to switch between separate accounts and a unified list. New installations start unified. The Mailbox column shows the account for each row. Spam and Trash use each account’s folder settings. Custom folders match by full path. Mixed selections stay in their original accounts, and a missing destination blocks the move. The adjacent trash icon opens a separate review for permanent cleanup across accounts.

## How smart are the agents?

Version 0.40.0 uses one local language model for three jobs. Your corrections change which examples and patterns the app supplies for a decision. The model weights stay unchanged, and the instructions you write stay yours.

| Agent | What it can learn or do | Where to check it |
| --- | --- | --- |
| Spam | Distinguish a reply to your post from a digest sent by the same address. A correction can influence the next review. | Inspect Spam agent → Patterns and Conflicts |
| Stars | Learn what you want to revisit, including mail without a deadline. Use **Set star (learn)** or **Remove star (learn)** to teach a preference. | Inspect Stars agent → Examples |
| Assistant | Summarize recent mail, answer follow-up questions and explain saved decisions. Chat history provides context without training the sorting agents. | Inspect Assistant agent for chat and briefing instructions |

**How we tested it.** We gave a local Qwen3.8 27B model two fictional senders. For each, the app learned from one message marked legitimate and 30 copies of an unwanted message. After compaction, we changed the wording and tested four new subjects. The model kept a personal reply and a delivery update, and classified a recommendation and a sale as spam.

**What that result means.** The test shows that a rare exception can survive compaction. Four synthetic messages cannot predict accuracy on your mailbox. The comparison uses the same account and sender address, so a service that rotates addresses may need more examples. Vague subjects, similar templates and misleading messages can still cause mistakes. Summaries can omit details. Open the original message before acting on an important claim.

**Try it safely.** In **Settings → Agents**, turn off automatic spam moves and automatic stars while leaving personalization on. Run a review and open **Show decision history** on a message. Check the recommendation and the examples that informed it. Enable automatic actions when the results suit your mail. Reviews mark messages Done even with automatic actions off.

## Multilingual mail in 0.37.0

**Agents → Spam agent → Usual mail languages** defaults to English, German and Russian. The agent checks other languages more critically. It considers the main text, expected transactions and specific corrections before deciding. A foreign name or a multilingual footer alone should have no effect. Clear the field to remove the preference.

**Agents → Assistant agent** lets you choose the reply language. By default the local model follows the question and uses English for bare IDs and commands. Summaries keep the original subject and request a translation for languages outside your usual list. Translation quality depends on your local model. Recent summaries are cached in memory until the app quits or the cache evicts them.

The default text filters now preserve international writing systems and continuous prose. Updating replaces the previous factory filters while preserving custom rules. Saved learning examples retain their original text. The next analysis uses the new filters. Earlier chat replies stay unchanged, so request the ID again for a new summary. Chat now uses compact paragraphs and colored date bands with the full date for Today.

## Reports and chat in 0.36.0

Agent chat groups recent exchanges by day, then by week and month. Mail listings use local dates and include times for the last seven days. Tap a Telegram mail command like `/EC1` to request a summary immediately. It leaves the message in place.

Reports now include sender and subject information. Check who can see your notifications and Telegram chat. The first report after upgrading can include counts for earlier arrivals without individual listings. The app starts tracking those IDs with the next sync.

## Header and model recovery

Quit the old app and replace it with the new one. Keep your existing settings and mail cache. On startup the app checks locally saved originals for misplaced header fields, including a parent message’s ID stored on a reply. This check uses downloaded source and does not reread every mailbox. Messages without saved originals cannot be checked this way.

The IMAP reader now keeps missing fields in position and handles folded message IDs and split UTF-8 characters. If a folder sync reports incomplete headers, retry **Sync**. The app skips incomplete responses to avoid storing guessed values.

If a local model returns separate spam and attention flags, the app accepts them when both decisions are clear and a reason is present. For invalid or contradictory answers, it retries once with clearer formatting instructions. If validation still fails, the email stays pending. Check the selected model under **Settings → Local models**, then use **Run now** to retry.

## Get started

**From the ZIP** · On an Apple silicon Mac running macOS 14 or later, extract the archive and move MacEmailAgent.app into Applications. The app is locally signed and has not been notarized. macOS may block it on first launch. Verify the source before opening. On an update, quit the previous process first. Review notification permissions and the timer after reopening.

Open **macemailagent-setup/SKILL.md** for a short setup walkthrough. To use it with Codex, copy the macemailagent-setup folder into ~/.codex/skills/ and start a new session. Fresh installs already use settings-example.json with no accounts or credentials. Importing settings replaces configuration. Export a private backup before importing. The app keeps its data outside the bundle.

**From source** · Install Apple Command Line Tools and build from the repository root.

```sh
./build.sh
open build/MacEmailAgent.app
```

1. In **Settings → Mailboxes**, click **Add mailbox**. Enter the login, incoming server and password. IMAP with TLS uses port 993 by default. Choose OAuth2 if required. **Test connection and find folders** checks the login and lists selectable folders. Choose Spam, Trash and Sent. The app uses this mapping to keep Sent separate from Trash and Spam.
2. Start oMLX and open **Local models**. Choose a saved profile or click **Add model** to list the models on the current server. For another server, enter its local API address and click **Find models** or **Refresh list**. Select the model, then click **Test model**. The default endpoint is `http://127.0.0.1:1235/v1`. The manual Model ID field is available if listing fails.
3. Click **Save**, then **Close**. **Sync** refreshes mail without starting classification. The first Inbox fetch defaults to 1,500 messages. Existing mail starts Done.
4. In **Sorting & learning**, set the timer interval and startup behavior. The timer starts off unless **When the app opens → Last state** is selected. Keep the app running and the Mac awake. Closing the window keeps the timer running.

![Local model setup with the server, profile and model picker](img/guide/models.png)

## Sort spam in the background

Choose **Run now** for a single pass or turn on the timer for ongoing sorting. Close the window to let the agent work in the background. Use the menu bar envelope to reopen it. Quitting stops monitoring.

To correct a mistake, drag a message from Spam back to Inbox. To teach the agent about spam it missed, drag the message from Inbox to Spam. Other folder moves do not teach the agent.

Run and the timer process messages with Done clear. Spam moves to the designated folder, mail worth revisiting gets an Attention star and ordinary mail stays in place. Successful processing checks Done. Open **Agents** to edit the criteria and click **Save** once.

Click the **Attention star** to mark mail for later or clear the mark. Clicking never teaches the agent. Right-click a message and choose **Set star (learn)** to flag similar mail in future or **Remove star (learn)** to teach that similar mail needs no attention. Moving a starred message from Inbox to Spam with learning also teaches that similar messages need no Attention star. The original star stays in place. Incoming starred spam and one-time moves teach nothing. Both star learning actions teach from every selected email, even when its star already matches. The highlighted rows and rotating toolbar icon show activity. The Learning button confirms how many were saved. The latest correction for that message takes precedence. Review feedback under **Learning**.

**Spam agent** and **Stars agent** share a final classification call. Each has its own instructions, automatic action switch and personalization switch. With automatic action off, the recommendation appears in decision history and the message is marked Done. Spam takes priority over stars.

The Spam agent compares the purpose of mail from the same address. When it finds distinct examples you kept and rejected, a separate local model pass compares the new message with one example from each side. This helps distinguish a personal reply from a digest or a delivery update from an offer. The examples share one matching slot. Spam personalization and the match limit control this feature. A manual sender override takes priority.

**Assistant agent** controls the style of chat responses and Inbox and Spam briefings. Choose whether to use recent conversation and how many messages to summarize per folder and account. Turning off conversation context leaves the transcript intact.

**Learning** shows patterns for the current account and recent corrections. Before the first compaction, each agent looks at the latest 500 feedback examples per outcome. Recent feedback counts more, contradictory evidence can suppress a pattern, and automatic predictions are excluded. A close sender and subject match can count after one correction. The model weighs matching patterns alongside the current message. Decision history shows which patterns it received.

**Patterns per agent** limits how many matches each agent uses per email. Zero pauses personalization. **Messages per folder** limits the explicit learn-from-mailbox action.

## Compact learning

Choose **Settings → Agents → Analyze and compact all learning** for a local analysis of all saved feedback. It runs separately for Spam and Stars within each account. It excludes automatic decisions, chat and message bodies beyond saved excerpts. The Assistant uses its own instructions and conversation settings.

For example, “Project monthly review”, “Project annual review” and “Project budget review” can become a single preference for “project … review”. This needs at least three consistent examples and two distinct subjects. A contrary example suspends that generalization. Review the evidence under **Conflicts**.

Each analysis replaces the previous working set with up to 128 automatic patterns per agent and account. Explicit controls are separate. New feedback applies between runs. This bounds the learned rules used for sorting. Original corrections, history and your written instructions remain on disk.

**Compact learning daily** defaults to **03:00** local time and runs only while the agent timer is on. Choose a different hour or disable the schedule and click **Save**. The app catches up on missed runs when it is awake and the agent timer is on. Manual analysis works with the timer off. A manual run also covers that day.

## Inspect learning

Settings → Agents totals feedback across saved accounts, excluding automatic predictions. Usable rules are patterns eligible to match when personalization is on. Mixed counts current patterns with evidence on both sides, including withheld ones. Overrides counts usable rules you corrected. Assistant shows saved chat activity and text size. Prompt size tracks the editable instructions as you type. Learned rules are stored separately.

Click **Learning** or choose **Settings → Agents**. Each Inspect button opens only that agent. For Spam and Stars, select the account to examine. Search **Patterns** for senders and phrases. **Conflicts** lists patterns with evidence on both sides. The percentage measures weighted agreement among examples, not the probability that a message is spam.

Choose **Disable** to pause a pattern or select a label to correct it. **Use learned result** removes a manual override. **Forget** excludes past examples from that pattern alone. It can form again from new feedback. Changes take effect immediately. **Examples** includes excluded automatic predictions. **History** shows recorded corrections and decisions.

Right-click an email and choose **Preview agent prompt** to see the current classification messages from saved settings and cached mail. When a comparison is planned, the preview shows both requests. The comparison result becomes available during the run. Opening the preview makes no model call. The Assistant inspector shows the system templates for chat and briefings. Conversation history, tool results and live mailbox counts vary by request.

## Find pending mail and review decisions

Switch to **From**, **To** or **Subject** for A → Z (↑). **Date** starts with the newest messages and **ID** with the highest number (↓). Clicking the same heading again reverses the order. The list scrolls to the first row after sorting. Each folder in each account remembers its own sort column and direction. Column order, widths and address display remain shared.

Each folder remembers the selected email and scroll position for one hour after the last change. With the message list focused, press **Delete** to move the selection to Trash without learning. Delete has no effect inside Trash.

Click the magnifying glass in **Search or filter** and choose **Pending**. The status bar shows how many visible messages in the current folder still need attention. **Sync** retrieves mail. **Run now** processes it. If the timer is off, pending messages wait for a manual run.

- Combine filters with words, for example `is:pending invoice` or `is:done is:starred`. Use `has:attachment` for cached attachments and `#6A` for a message ID. To find the literal text “#6A”, use `"#6A"`.
- Right-click one message and choose **Show decision history** to see saved reasons, previous moves and lessons. The history follows the message when this app moves it. The initial sync can mark a message Done without a model decision.
- For a fresh judgment after a manual correction, return the message to Inbox and choose **Request a fresh decision on next run**. This overrides the previous move for that review. The next verdict may move the message again.
- If a download fails, the message stays pending. Sync, then run again. A model outage pauses classification until a later run.

## Ask the agent about your email

Open **Chat** (⌘L) on the Mac. For phone access, use a dedicated bot, select your own private chat and enable **Allow Agent chat in this private chat** in Settings → Telegram. Save and send `/help`. The Mac must be awake with MacEmailAgent running. You can close the window and leave the sorting timer off.

| Ask or type | What happens |
| --- | --- |
| Check new messages and give me a report · `/brief` | Sync and summarize Inbox and Spam separately for the last seven days. The default is six messages per folder and account. Excerpts appear if the model is unavailable. |
| What is EC1 about? · `EC1` · `#EC1` · `/EC1` | Summarize one message. |
| What’s new? · `/new` | Shows up to six recent cached Inbox messages per account and pending counts. |
| Show my mailboxes · `/mailboxes` | Lists accounts, folders and cached message counts. |
| Check email · `/check` | Syncs all accounts without sorting. Reports the time, number of accounts checked and new Inbox arrivals, then shows recent mail. |
| Run the agent · `/run` | Requests a full sync and processing pass. Use `/status` for progress. |
| `/attention` | Lists up to ten starred messages per account. |
| Mark #1A as spam · `/spam 1A 2B` | Checks the full list, skips duplicates and learns from each Inbox move to Spam. |
| Mark #1A as not spam · `/unspam 1A` | Returns the message to Inbox and learns from the correction. |
| `/star 1A` · `/unstar 1A` | Changes the Attention star without learning. |
| `/important 1A` · `/unimportant 1A` | Adds or removes a star and records the correction. |

Replace 1A with a message’s short ID. Separate IDs for `/spam` with spaces or commas. Other actions take one ID. Other questions, such as “Why was #1A moved?”, use the local model with read-only mail tools. Telegram replies may include private mail details. Phone requests and replies appear in the Mac transcript. Enable “Mirror Mac questions and replies to Telegram” to share new Mac exchanges and use recent conversation history on both devices. This may send private email details to your Telegram account. With mirroring off, Mac questions stay local and each Telegram question starts without transcript context.

Only direct messages from the configured private account can trigger commands. The app ignores forwards, edits, group messages and messages older than ten minutes. Use one polling client per bot. Turn off the chat checkbox to keep alerts only.

## Optional Telegram alerts

Open **Settings → Telegram → Open BotFather**. Use `/newbot`, paste the token, then open the new bot and tap Start. Click **Verify bot and find chats**, choose a conversation and save. This lookup reads recent bot updates without sending a test message. If another client handles updates, enter the chat ID manually. Clear both fields to disconnect. Telegram delivery leaves this Mac. Attention alerts include the account, short message ID, sender, subject and reason. These details also leave your Mac when you enable Telegram delivery. Connection and model alerts include only service status and the account ID. Choose daily or weekly reports under **Alerts & reports**. Agent chat keeps a copy. Each report counts arrivals and moves to Spam since the last successful report and lists new mail still in Inbox with ★ for Attention. Counts carry forward if delivery fails on every enabled channel.

## Inspect a message

![The mail window with From and To, message details and Agent chat](img/guide/mail.png)

The screenshots use fictional mail. Check **From** to show sender addresses only. Check **To** to show recipient addresses only. Uncheck either to prefer names. When a name is missing, the address stays visible. The two choices are saved independently. Click the header text to sort, drag its edge to resize or scroll horizontally to reach hidden columns.

## Everyday use

| Action | Result |
| --- | --- |
| Sync ⇧⌘R | Refresh accounts and flags. Leave pending mail for the next run. |
| Run now ⌘R | Sync, judge pending messages newest first, then sync again. |
| Done | Check to skip. Clear to request processing. Opening mail leaves this setting unchanged. |
| Star | Toggle the Attention star without teaching. IMAP synchronizes the flag. POP3 stores changes locally. |
| Drag between folders | Move one or more messages within the same account. Only Inbox ↔ designated Spam teaches the assistant. For those moves, choose **once** from the context menu to skip learning. |
| Move out of spam | Return to Inbox. Choose **learn** to provide an example or **once** to change only that message. |
| Chat ⌘L | Ask about a short message ID, for example “Why did you move #6A?” |
| Log ⇧⌘L | Search recorded reasons, lessons and errors. Filter by category and severity. |
| Stop (red square) ⌘. | Cancel the dialog to continue or confirm **Stop Everything** to interrupt work and turn off the timer. |
| Finish & stop (gray square) ⌥⌘. | Disable the timer and finish the current unit of work. |

Search applies to the open folder and cached text. Try `invoice "Project Atlas" 202?` or `statem*`. Click headers to sort. Drag dividers or reorder columns. Chat and Log open independently under the message list in the middle pane. Log stays below Chat. The folders and reader keep their full height.

## Privacy and recovery

- **Settings exports include passwords, API keys and tokens.** Keep exports and backups private. The app stores local data under `~/Library/Application Support/MacEmailAgent/`. The JSON settings, SQLite cache, attachments, logs and Telegram outbox can contain personal information. A failed Telegram delivery may be recorded in the local outbox. The app does not automatically resend outbox entries.
- Keep TLS certificate verification enabled. A certificate error can indicate the wrong server. Check the hostname and certificate with the provider. The ignore-errors setting affects all mail accounts.
- The model endpoint must use loopback. Guardrails filter model input. They leave the source message intact. HTML defaults to no network. Remote media may disclose that you opened an email. JavaScript is disabled in every mode.
- If the model fails, check **Local models → Test model**, then retry **Run now**. Sync and reading remain available. If a move reports a missing COPYUID, inspect both folders before retrying. The server may already have copied the message.
- Click **Empty Trash & Junk…** below the mailbox list to review Trash, Junk and Spam across all IMAP accounts together. Check the folder names, server counts and any skipped folders. **Delete Permanently** removes the listed messages, including hidden and server-only mail, without learning. Cancel is the default. Folders stay in place. A folder that changes during confirmation is skipped. Other confirmed folders can still be emptied. Sync before retrying skipped folders. This action requires UID EXPUNGE and is available only in the Mac app.
- Right-click an IMAP folder and choose **Delete All Messages…**. Check the account, folder and server count. Confirmation permanently removes all messages, including hidden and unsynced mail, without moving them to Trash. The folder stays. Cancel is the default. This manual action requires UID EXPUNGE and is unavailable to the agent.
- **Empty Trash permanently removes all messages in the indicated Trash folders.** Review the confirmation carefully. Only you can empty Trash.

## License

MIT License

Copyright (c) 2026 MacEmailAgent contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

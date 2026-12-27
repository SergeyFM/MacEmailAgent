# MacEmailAgent

**MacEmailAgent sorts spam in the background on your Mac.** Keep using your usual email app. A local AI model checks incoming mail, moves spam to each account’s Spam folder and learns from your corrections.

You can also **ask the agent about your email**. Try “What are my new emails about?” for a short briefing, or “Why did you move #6A?” to review a specific decision.

![Illustrated tour of the timer, spam learning, email summaries and private reading](img/guide/overview.png)

## Get started

**From the ZIP** · On an Apple silicon Mac running macOS 14 or later, extract the archive and move MacEmailAgent.app into Applications. The app is locally signed and has not been notarized. macOS may block it on first launch. Verify the source before opening. On an update, quit the previous process first. Review notification permissions and the timer after reopening.

Use Settings to configure your account. The included settings-expample.json is an optional template with placeholder accounts and blank secrets. Importing settings replaces configuration. Export a private backup before importing. The app keeps its data outside the bundle.

**From source** · Install Apple Command Line Tools and build from the repository root.

```sh
./build.sh
open build/MacEmailAgent.app
```

1. In **Settings → Mailboxes**, click **Add mailbox**. Enter the login, incoming server and password. IMAP with TLS uses port 993 by default. Choose OAuth2 if required. **Test connection and find folders** checks the login and lists selectable folders. Choose Spam, Trash and Sent. Enable SMTP only if you want to send mail.
2. Start oMLX and open **Local models**. Choose a saved profile or click **Add model** to list the models on the current server. For another server, enter its local API address and click **Find models** or **Refresh list**. Select the model, then click **Test model**. The default endpoint is `http://127.0.0.1:1235/v1`. The manual Model ID field is available if listing fails.
3. Click **Save**, then **Close**. **Sync** refreshes mail without starting classification. The first Inbox fetch defaults to 1,500 messages. Existing mail starts Done.
4. In **Sorting & learning**, set the timer interval and startup behavior. The timer starts off unless **When the app opens → Last state** is selected. Keep the app running and the Mac awake. Closing the window keeps the timer running.

![Local model setup with the server, profile and model picker](img/guide/models.png)

## Sort spam in the background

Choose **Run now** for a single pass or turn on the timer for ongoing sorting. Close the window to let the agent work in the background. Use the menu bar envelope to reopen it. Quitting stops monitoring.

To correct a mistake, drag a message from Spam back to Inbox. To teach the agent about spam it missed, drag the message from Inbox to Spam. Other folder moves do not teach the agent.

Run and the timer process messages with Done clear. Spam moves to the designated folder, important mail gets a star and ordinary mail stays in place. Successful processing checks Done. Open **Instructions** to edit the criteria and click **Save** once.

**Examples per category** controls how many recent examples the model sees. Zero also excludes stored lessons. Click Learning at the bottom right of the mail window to review recent lessons and see which ones are in use. A learning move saves an example immediately. The local model then writes a lesson. These corrections guide future requests without changing the model weights or editing your instructions. **Messages per folder** limits the explicit learn-from-mailbox action. Changing that number never starts learning.

## Find pending mail and review decisions

Click the magnifying glass in **Search or filter** and choose **Pending**. The status bar shows how many visible messages in the current folder still need attention. **Sync** retrieves mail. **Run now** processes it. If the timer is off, pending messages wait for a manual run.

- Combine filters with words, for example `is:pending invoice` or `is:done is:starred`. Use `has:attachment` for cached attachments and `#6A` for a message ID. To find the literal text “#6A”, use `"#6A"`.
- Right-click one message and choose **Show decision history** to see saved reasons, previous moves and lessons. The history follows the message when this app moves it. The initial sync can mark a message Done without a model decision.
- For a fresh judgment after a manual correction, return the message to Inbox and choose **Request a fresh decision on next run**. This overrides the previous move for that review. The next verdict may move the message again.
- If a download fails, the message stays pending. Sync, then run again. A model outage pauses classification until a later run.

## Ask the agent about your email

Open **Chat** (⌘L) on the Mac. For phone access, use a dedicated bot, select your own private chat and enable **Allow Agent chat in this private chat** in Settings → Telegram. Save and send `/help`. The Mac must be awake with MacEmailAgent running. You can close the window and leave the sorting timer off.

| Ask or type | What happens |
| --- | --- |
| What are my new emails about? · `/brief` | Sync and summarize up to six new Inbox arrivals per account. If nothing arrived, summarize the latest six cached Inbox messages per account. If the model cannot provide a summary, show excerpts. |
| What’s new? · `/new` | Shows up to six recent cached Inbox messages per account and pending counts. |
| Show my mailboxes · `/mailboxes` | Lists accounts, folders and cached message counts. |
| Check email · `/check` | Syncs all accounts without sorting. Reports the time, number of accounts checked and new Inbox arrivals, then shows recent mail. |
| Run the agent · `/run` | Requests a full sync and processing pass. Use `/status` for progress. |
| `/important` | Lists up to ten starred messages per account. |
| Mark #1A as spam · `/spam 1A` | Moves the Inbox message to Spam and learns from the correction. |
| Mark #1A as not spam · `/unspam 1A` | Returns the message to Inbox and learns from the correction. |
| `/important 1A` · `/unimportant 1A` | Adds or removes a star and records the correction. |

Replace 1A with a message’s short ID. Use one ID per action. Other questions, such as “Why was #1A moved?”, use the local model with read-only mail tools. Telegram replies may include private mail details. Phone requests and replies appear in the Mac transcript. Enable “Mirror Mac questions and replies to Telegram” to share new Mac exchanges and use recent conversation history on both devices. This may send private email details to your Telegram account. With mirroring off, Mac questions stay local and each Telegram question starts without transcript context.

Only direct messages from the configured private account can trigger commands. The app ignores forwards, edits, group messages and messages older than ten minutes. Use one polling client per bot. Turn off the chat checkbox to keep alerts only.

## Optional Telegram alerts

Open **Settings → Telegram → Open BotFather**. Use `/newbot`, paste the token, then open the new bot and tap Start. Click **Verify bot and find chats**, choose a conversation and save. This lookup reads recent bot updates without sending a test message. If another client handles updates, enter the chat ID manually. Clear both fields to disconnect. Telegram delivery leaves this Mac. Important-mail alerts include the account and short message ID. Connection and model alerts include only service status and the account ID. Choose daily or weekly counts under **Alerts & reports**. Counts carry forward if delivery fails on every enabled channel.

## Inspect a message

![The mail window with From and To, message details and Agent chat](img/guide/mail.png)

The screenshots use fictional mail. Check **From** to show sender addresses only. Check **To** to show recipient addresses only. Uncheck either to prefer names. When a name is missing, the address stays visible. The two choices are saved independently. Click the header text to sort, drag its edge to resize or scroll horizontally to reach hidden columns.

## Everyday use

| Action | Result |
| --- | --- |
| Sync ⇧⌘R | Refresh accounts and flags. Leave pending mail for the next run. |
| Run now ⌘R | Sync, judge pending messages newest first, then sync again. |
| Done | Check to skip. Clear to request processing. Opening mail leaves this setting unchanged. |
| Star | Set or remove importance. IMAP synchronizes the flag. POP3 stores changes locally. |
| Drag between folders | Move one or more messages within the same account. Only Inbox ↔ designated Spam teaches the assistant. For those moves, choose **once** from the context menu to skip learning. |
| Move out of spam | Return to Inbox. Choose **learn** to provide an example or **once** to change only that message. |
| Chat ⌘L | Ask about a short message ID, for example “Why did you move #6A?” |
| Log ⇧⌘L | Search recorded reasons, lessons and errors. Filter by category and severity. |
| Stop ⌘. | Cancel the dialog to continue or confirm **Stop Everything** to interrupt work and turn off the timer. |
| Finish & stop ⌥⌘. | Disable the timer and finish the current unit of work. |
| New Message ⌘N | Compose plain text from the selected account. Verify the sender, then use Send or ⌘Return. A missing Sent copy after acceptance does not require resubmission. |

Search applies to the open folder and cached text. Try `invoice "Project Atlas" 202?` or `statem*`. Click headers to sort. Drag dividers or reorder columns. Chat and Log open independently under the message list in the middle pane. Log stays below Chat. The folders and reader keep their full height.

For outgoing mail, use addresses such as `person@example.org` or `Name <person@example.org>`. Separate recipients with commas or semicolons. Closing an unsent message prompts before discarding it. Drafts are held in memory.

## Privacy and recovery

- **Settings exports include passwords, API keys and tokens.** Keep exports and backups private. The app stores local data under `~/Library/Application Support/MacEmailAgent/`. The JSON settings, SQLite cache, attachments, logs and Telegram outbox can contain personal information. A failed Telegram delivery may be recorded in the local outbox. The app does not automatically resend outbox entries.
- Keep TLS certificate verification enabled. A certificate error can indicate the wrong server. Check the hostname and certificate with the provider. The ignore-errors setting affects all mail accounts.
- The model endpoint must use loopback. Guardrails filter model input. They leave the source message intact. HTML defaults to no network. Remote media may disclose that you opened an email. JavaScript is disabled in every mode.
- If the model fails, check **Local models → Test model**, then retry **Run now**. Sync and reading remain available. If a move reports a missing COPYUID, inspect both folders before retrying. The server may already have copied the message.
- Right-click an IMAP folder and choose **Delete All Messages…**. Check the account, folder and server count. Confirmation permanently removes all messages, including hidden and unsynced mail, without moving them to Trash. The folder stays. Cancel is the default. This manual action requires UID EXPUNGE and is unavailable to the agent.
- **Empty Trash permanently removes all messages in the indicated Trash folders.** Review the confirmation carefully. The agent cannot empty Trash or send mail.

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

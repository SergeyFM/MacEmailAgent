# MacEmailAgent

**Keep the receipt. Skip the sale. Catch the deadline.** MacEmailAgent uses a local AI model to sort mail, flag important messages and answer questions across your accounts. Keep writing and replying in your usual email app.

[**Download for Apple silicon**](https://github.com/SergeyFM/MacEmailAgent/releases/latest) · [First run](#try-it-on-your-mail) · [Set up with your agent](#let-your-agent-set-it-up)

![MacEmailAgent highlights deadlines, answers questions, blocks remote images and counts today’s mail](img/guide/features.png)

- **See your whole day.** The blue **Today** total combines Inbox and Spam across accounts, even after a quiet check. Click it for mailbox totals and the latest decisions. Open any reviewed email by clicking its ID.
- **Find what needs a reply.** Ask “What emails today?” for a list or type `/week` for a weekly briefing. Type an ID like `/1A` to see the folder, status and a detailed summary.
- **Get a heads-up about deadlines.** The agent can star important messages and alert you on your Mac. IMAP syncs moves and stars to your other devices.
- **Correct a mistake.** Ask “Why did you move #6A?” Choose **learn** to guide future decisions or **once** for a single message. Work and personal accounts keep separate examples.
- **Run the AI on your Mac.** Classification and summaries use your local model. The reader blocks remote images by default. You choose whether to enable Telegram.

[Chat commands](#chat-commands) · [How learning works](#how-learning-works) · [Find your files](#find-your-files) · [Privacy and recovery](#privacy-and-recovery)

## Try it on your mail

You’ll need an Apple silicon Mac running macOS 14 or later, a mailbox and a local model server such as oMLX with an OpenAI-compatible chat model installed. IMAP gives you synchronized folders and stars. With POP3, filing and stars stay on this Mac.

**Install from the ZIP.** Extract the archive, move MacEmailAgent.app to Applications and open it. The app is locally signed and has not been notarized. macOS may block the first launch. Verify the source before opening. If you’re upgrading, quit the previous copy first. Your profile lives outside the app.

**Alternatively, build from source.** With Apple Command Line Tools installed, run these commands from the repository root.

```sh
./build.sh
open build/MacEmailAgent.app
```

### Let your agent set it up

Show **[SKILL.md](skills/macemailagent-setup/SKILL.md)** to any AI agent that can run commands on your Mac. You can attach it or paste its contents. Here’s a starting point.

> Set up MacEmailAgent for my IMAP mailbox using my local model. Ask me for anything missing. Leave automatic moves and stars off so I can review the first decisions.

Your agent can apply the changes directly. There’s no skill installation, file copying or settings import. If the app is open, it needs to quit briefly. Give the agent access to credentials through a private source, or enter them yourself in Settings. Keep passwords out of chat.

Once configured, skip to [your first briefing](#get-your-first-briefing).

### Set up by hand

1. Open **Settings → Mailboxes → Add mailbox**. Enter your login and incoming server. IMAP with TLS usually uses port 993. Choose OAuth2 if your provider requires it. Click **Test connection and find folders** and choose distinct Spam, Trash and Sent folders.
2. In **Providers & models**, select a provider or click **Add provider**. The default address is `http://127.0.0.1:1235/v1`. Click **Find models**, check the models you want and select one **Default**. Turn on **Prefer an already loaded model** to reuse them. Click **Test model**, then **Save**.
3. Leave the timer off. Click **Save**, then **Close**.

### Get your first briefing

1. Press **⇧⌘R** to sync. The first sync marks existing mail Done so your archive stays put. The initial Inbox limit is 1,500 messages per account.
2. Open **Chat** with **⌘L** and enter `/week`. Pick an ID from the briefing and type it back, for example `#1A`, to read a more detailed summary. An ID like `/ED6` also shows the account, folder, read status, Done or Pending, and Attention star.

![Two fictional accounts in one Inbox, with Agent chat below the message list and a selected email on the right](img/guide/unified.png)

### Preview a decision

In **Settings → Agents**, turn off **Move detected spam automatically** and **Set Attention stars and send alerts automatically**. Save and close Settings.

Right-click a familiar Inbox message and choose **Request a fresh decision on next run**. Use **Search or filter → Pending** to see what’s waiting in this folder. Then press **⌘R** to run the agent. It reviews pending mail across all accounts, including new arrivals. With both actions off, completed reviews mark messages Done and record recommendations without moving or starring them.

Right-click the message again and choose **Show decision history**. Compare the reason and examples with the original email. You can enable moves and stars independently when you’re ready.

### Let it work in the background

Choose an interval and startup behavior in **Settings → Sorting & learning**. Turn on the timer and close the window. Keep your Mac awake and the app running. The envelope in the menu bar reopens the window. Quitting stops monitoring.

Continue writing, replying and forwarding in your usual email app. MacEmailAgent cannot send email.

## Chat commands

Press **⌘L** to open Agent chat at the newest message. Scroll up to read older messages without losing your place during refresh. Try **“What emails today?”** for a list, **“What are my new emails about?”** for a briefing, or **“Why did you move #6A?”** for the reasoning behind one decision. Use an ID from your own mailbox.

| Ask or type | What happens |
| --- | --- |
| What emails today? · `/today` or `/t` | Sync and list messages dated from 00:00 today in the Mac’s time zone, up to 50 per Inbox and Spam folder per account. |
| Check new messages and give me a report · `/week` or `/w` | Sync and summarize Inbox mail and list Spam by ID and subject from 00:00 seven calendar days ago through now. The default is six messages per folder and account. Inbox excerpts appear if the model is unavailable. |
| What is EC1 about? · `EC1` · `#EC1` · `/EC1` | Show the account, folder, read status, Done status and star, then summarize the message. |
| `/report` or `/r` | Extend the last delivered report through now without resetting counts. At 11 AM after a normal 8 AM daily report, this covers 27 hours. |
| `/reportfull` or `/rf` | List arrivals from the same extended report window, grouped by account and current folder, including Spam. Use a message ID to read more. Older mail moved to Spam counts as a move only. |
| Show my mailboxes · `/mailboxes` | Lists accounts, folders and cached message counts. |
| Check email · `/check` | Syncs all accounts without sorting. Reports the time, number of accounts checked and new Inbox arrivals, then shows recent mail. |
| Run the agent · `/run` | Requests a full sync and processing pass. Use `/status` for progress. |
| `/attention` | Lists up to ten starred messages per account. |
| Mark #1A as spam · `/spam 1A 2B` | Checks the full list, skips duplicates and learns from each Inbox move to Spam. Each confirmation includes the sender and subject. |
| Mark #1A as not spam · `/unspam 1A` | Returns the message to Inbox and learns from the correction. |
| `/star 1A` · `/unstar 1A` | Changes the Attention star without learning. |
| `/important 1A` · `/unimportant 1A` | Adds or removes a star and records the correction. |

Replace 1A with a message’s short ID. Separate IDs for `/spam` with spaces or commas. Other actions take one ID. Other questions, such as “Why was #1A moved?”, use the local model with read-only mail tools.

In **Settings → Agents → Assistant agent**, choose the briefing size, reply language and whether to use recent conversation history. Turning off context leaves the transcript intact.

### Multilingual mail

**Agents → Spam agent → Usual mail languages** defaults to English, German and Russian. The agent checks other languages more critically. It considers the main text, expected transactions and specific corrections before deciding. A foreign name or a multilingual footer alone should have no effect. Clear the field to remove the preference.

**Agents → Assistant agent** lets you choose the reply language. By default the local model follows the question and uses English for bare IDs and commands. Summaries keep the original subject and request a translation for languages outside your usual list. Translation quality depends on your local model. Recent summaries are cached in memory until the app quits or the cache evicts them.

Chat groups exchanges by day, week and month. Mail listings use local dates and include times for the last seven days.

## How learning works

One local model handles three jobs. **Spam** decides what to file, **Stars** identifies mail worth revisiting, and **Assistant** answers questions. The first two share a final decision, with Spam taking priority. Each has separate instructions in **Settings → Agents**.

![An example of three decisions for the same shop. Move the sale to Spam, keep the receipt and star the pickup deadline.](img/guide/three-decisions.png)

### Show the agent what you mean

| What you want | What to do |
| --- | --- |
| Teach that a promotion is unwanted | Drag it from Inbox to the account’s Spam folder. Dragging it back teaches the opposite. |
| Make a single exception | Right-click and choose the move marked **once**. Other folder moves also leave your preferences alone. |
| Remember a message for yourself | Click the star. This changes only the flag. |
| Teach what deserves attention | Choose **Set star (learn)** or **Remove star (learn)**. Both work on a selection, even if the stars already match. |
| Review a past decision | Right-click and choose **Show decision history**. The record follows messages moved by the app. |

A correction updates the examples supplied to the model. Your written instructions and the model weights stay the same. A learned move from Inbox to Spam on a starred message also teaches that similar mail needs no star. The original star stays in place. The latest correction for each decision takes precedence.

If you’ve kept a receipt and rejected a promotion from the same address, the Spam agent can ask the model to compare a new message with one example from each side. The two examples count as one match. A shop that uses different addresses may need more examples. Check the original before acting on an important summary.

![Agent settings with separate options for automatic moves, personalization and scheduled learning](img/guide/agents.png)

### See what influenced the decision

- **Learning** on the right counts saved lessons for the selected account. Spam filter lessons include both spam and legitimate mail. Star lessons record when you taught the agent to add or remove a star. Hover for the breakdown or click to inspect the agents. In **Settings → Agents**, each **Inspect** button opens a separate view. Choose the account for Spam or Stars.
- **Patterns** lets you search for senders and phrases. **Conflicts** shows evidence on both sides. A percentage measures agreement among examples, not the chance that the message is spam.
- **Disable** pauses a pattern. Pick a label to override it, or **Use learned result** to remove the override. **Forget** excludes past examples from that pattern. New feedback can teach it again.
- **Preview agent prompt** on a message shows what the app would send to the local model using current settings and cached mail. Opening it makes no model request. The Assistant inspector shows chat and briefing instructions.

### Manage older examples

Before the first analysis, each sorting agent considers the latest 500 feedback examples per outcome and account. Recent corrections carry more weight. Automatic predictions are excluded. **Max matching patterns per email per agent** sets a separate limit for Spam and Attention. Each uses its strongest matches for the current email. Zero pauses personalization and keeps saved patterns and corrections. **Messages per folder** limits the explicit learn-from-mailbox action.

**Analyze and compact all learning** reviews saved feedback and keeps up to 128 automatic patterns per sorting agent per account. For example, “Project monthly review”, “Project annual review” and “Project budget review” can become a preference for “project … review”. This needs three consistent examples across at least two subjects. A contrary example suspends the generalization.

**Agents → Learning compaction** compares active rules, active knowledge base size, rules used per email and learning tokens before and after the last rebuild. Size counts encoded active rules and supporting evidence. It excludes archived feedback and database overhead. Changes since the previous successful run count new feedback and added, removed or modified rules. The first run establishes the baseline.

**Learning context** covers the matching guidance included in the classification prompt. The app replays up to 100 recent feedback examples per account. It counts tokens locally using the configured default Splash model’s vocabulary when available, otherwise it estimates three UTF-8 bytes per token. Email content, instructions and separate purpose comparisons are excluded.

**View details** shows how many candidates overlapped and how many exceeded the 128 automatic slots per account and agent. These are counts from a full rebuild. An unchanged scheduled check keeps the previous results and records the skip. Manual analysis always rebuilds. Daily checks default to 03:00 local time with the timer on.

**Evaluate accuracy…** optionally classifies up to 12 held-out feedback excerpts per account with the saved default model. It compares learning from recent feedback against a compacted training set, excluding the test excerpts and duplicates from both. The result is a small sample of Spam and Attention accuracy. It does not update the live rules or move mail.

## Everyday use

| Action | Result |
| --- | --- |
| Sync ⇧⌘R | Refresh accounts and flags. Leave pending mail for the next run. |
| Run agent now ⌘R | Sync, judge pending messages newest first, then sync again. |
| Done | Check to skip. Clear to request processing. Opening mail leaves this setting unchanged. |
| Star | Toggle the Attention star without teaching. IMAP synchronizes the flag. POP3 stores changes locally. |
| Drag between folders | Move one or more messages within the same account. Only Inbox ↔ designated Spam teaches the assistant. For those moves, choose **once** from the context menu to skip learning. |
| Move out of spam | Return to Inbox. Choose **learn** to provide an example or **once** to change only that message. |
| Chat ⌘L | Ask about a short message ID, for example “Why did you move #6A?” |
| Log ⇧⌘L | Search recorded reasons, lessons and errors. Filter by category and severity. |
| Stop (red square) ⌘. | Click once to lift the glass cover, then again to stop. Click elsewhere or press Esc to cancel. ⌘. uses a confirmation dialog. Forced stop cancels active work, turns off the timer and pauses Telegram commands. Run or turn the timer on to resume commands. |
| Agent → Finish & stop ⌥⌘. | Disable the timer and finish the current unit of work. |

Search applies to the open folder and cached text. Try `invoice "Project Atlas" 202?` or `statem*`. Click headers to sort. Drag dividers or reorder columns. Chat and Log open independently under the message list in the middle pane. Log stays below Chat. The folders and reader keep their full height.

### Unified mailboxes

Use the tray icons below Mailboxes to switch between separate accounts and a unified list. New installations start unified. Each account gets a muted color. In separate view it highlights the mailbox name row. In unified view it highlights each message’s **Mailbox** cell. Choose a different shade in **Settings → Mailboxes → Mailbox color**, then save. Spam and Trash use each account’s folder settings. Custom folders match by full path. Mixed selections stay in their original accounts, and a missing destination blocks the move. The adjacent trash icon opens a separate review for permanent cleanup across accounts.

### Find pending mail and review decisions

The blue **Today** total counts all visible emails dated today in Inbox and Spam across accounts. It uses cached mail and resets at local midnight. Click it for a breakdown by account and the latest review. Each entry shows the subject, decision and reason. Click an ID to open that email in its current folder. A quiet check keeps the last email review available until you quit. The summary counts pending mail across accounts at the end of the run. The grey folder count beside it is live. When space is tight, Learning hides first, then the blue total. Widen the window to bring them back.

Switch to **From**, **To** or **Subject** for A → Z (↑). **Date** starts with the newest messages and **ID** with the highest number (↓). Clicking the same heading again reverses the order. The list scrolls to the first row after sorting. Each folder in each account remembers its own sort column and direction. Unified and separate views save independent column layouts. The address switches apply across views.

Each folder remembers the selected email and scroll position for one hour after the last change. With the message list focused, press **Delete** to move the selection to Trash without learning. Delete has no effect inside Trash.

Click the magnifying glass in **Search or filter** and choose **Pending**. The status bar shows how many visible messages in the current folder still need attention. **Sync** retrieves mail. **Run agent now** processes it. If the timer is off, pending messages wait for a manual run.

- Combine filters with words, for example `is:pending invoice` or `is:done is:starred`. Use `has:attachment` for cached attachments and `#6A` for a message ID. To find the literal text “#6A”, use `"#6A"`.
- Right-click one message and choose **Show decision history** to see saved reasons, previous moves and lessons. The history follows the message when this app moves it. The initial sync can mark a message Done without a model decision.
- For a fresh judgment after a manual correction, return the message to Inbox and choose **Request a fresh decision on next run**. This overrides the previous move for that review. The next verdict may move the message again.
- If a download fails, the message stays pending. Sync, then run again. A model outage pauses classification until a later run.

### Inspect a message

![Separate mailboxes with colored account headers, Agent chat and a message open in the offline HTML reader](img/guide/mail.png)

The screenshots use fictional mail. Check **From** to show sender addresses only. Check **To** to show recipient addresses only. Uncheck either to prefer names. When a name is missing, the address stays visible. The two choices are saved independently. Click the header text to sort, drag its edge to resize or scroll horizontally to reach hidden columns.

The reading mode applies to subsequent messages. Scripts, frames and form submission stay disabled. Remote content can tell a sender that you opened an email.

| Reading mode | What loads |
| --- | --- |
| Allow HTML, no network (default) | Formatted text, inline styles and embedded data images. WebKit blocks remote content. If the filter is unavailable the reader falls back to text. |
| Text mode | Plain text, extracted from HTML when needed. |
| Allow HTML with pictures, fonts and CSS | Remote images, fonts and stylesheets. |
| Full web view | Also permits audio and video with manual playback. |

Opening links launches an external app. Mail sync and body downloads still contact the mail provider. Use the braces button to inspect the message source. Preview attachments in the reader or save a copy.

## Reports and Telegram

**Want to check what went to Spam after your morning report?** Type `/rf` in Agent chat or your connected Telegram chat. Find the Spam folder under each account, then send a message ID like `/ED6` for a summary. If a message has moved, look in its current folder. The report flags arrivals whose details are no longer available.

With an 8 AM daily report, asking at 11 AM gives you 27 hours of activity with `/r` or `/rf`. Both include the last delivered report plus three more hours. Neither resets the counters for tomorrow.

![At 11 AM, today covers 11 hours, report and reportfull cover 27 hours and week covers seven days plus 11 hours](img/guide/report-windows.png)

In **Settings → Alerts & reports**, choose daily or weekly reports and set **Report time** (default 8 AM local time). With the timer on, the agent checks at the scheduled time. Delivery follows a successful run and can be later if the Mac is asleep or the agent is busy. Each report shows its local start and end times and elapsed hours since the previous successful report (normally 24 hours for daily reports). It counts arrivals and Spam moves in that interval. Moving older messages can make the move count higher than arrivals. It also lists new messages still in Inbox, with ★ for Attention. Agent chat keeps a copy. Counts carry forward if delivery fails on every enabled channel.

![Alerts and reports settings with separate ten-minute delays for mail and model alerts and a daily report at 8 AM](img/guide/reports.png)

**Today and the scheduled report cover different periods.** Today counts messages dated since local midnight that are still in Inbox or Spam. The report counts arrivals and Spam moves since the previous successful report.

### Connection alerts

Agent chat records mail connection alerts, local model alerts and Attention notifications. Set **Settings → Alerts & reports → Alert delays** separately for mail sync and local model processing. Both default to 10 minutes and accept 0–1,440 minutes. Set either to 0 for immediate alerts. A failure is logged immediately. The next failed attempt at or after the delay triggers a notice. A successful attempt clears the wait and only announces recovery if a notice went out. Repeated failure alerts are limited to one every 30 minutes. The delay changes when you get notified, leaving the check schedule unchanged.

Mail sync is tracked per account. The local model is shared across accounts. A model can be running but run out of output tokens before it returns a sorting decision. The alert distinguishes an unusable reply from a timeout or unreachable server. A valid processing result clears the alert.

### Get alerts on your phone

Open **Settings → Telegram → Open BotFather**. Use `/newbot` to create a dedicated bot. Paste the token in Settings, open the new bot and tap Start. Click **Verify bot and find chats**, choose a conversation and save. This reads recent updates without sending a test message. You can enter the chat ID manually. Clear both fields to disconnect.

**Telegram delivery leaves your Mac.** Attention alerts include the account, message ID, sender, subject and reason. Connection and model alerts include the account ID, service status, a short fixed explanation and elapsed minutes when available.

### Ask questions from Telegram

Choose your own private chat, enable **Allow Agent chat in this private chat**, save and send `/help`. The Mac must be awake with MacEmailAgent running. You can leave the sorting timer off.

Telegram replies may include private mail details. Phone requests and replies appear in the Mac transcript. Enable **Mirror Mac questions and replies to Telegram** to share new Mac exchanges and use recent conversation history on both devices. This may send private email details to your Telegram account. With mirroring off, Mac questions stay local and each Telegram question starts without transcript context.

Only direct messages from the configured private account can trigger commands. The app ignores forwards, edits, group messages and messages older than ten minutes. Use one polling client per bot. Turn off the chat checkbox to keep alerts only.

## Local model setup

Open **Settings → Providers & models** and select the active provider. Only local servers are supported. Click **Find models** or enter a model ID and click **Add ID**. Check **Use model** for each model you want, then select **Default** on one row. The default stays checked.

Choose **Reasoning** separately for each model. **Server** lets the provider decide. **Off** disables thinking. For the Splash models, Qwen4 maps Medium to Low, while Qwen3.8 supports Medium directly. Higher effort may take longer.

**Chat tool limit** caps tool calls for one free-form question. Listing messages, opening two emails and replying through a tool uses four calls. The default is six. This setting does not limit automatic sorting or the number of emails in a listing.

| Prefer an already loaded model | Which model gets the request? |
| --- | --- |
| Off (initial setting) | Always the default, even if a different model is already running. |
| On | The most recently active loaded model among the default and checked alternatives. If none are loaded, the app requests the default. |

For example, if you choose Qwen4 as the default and check Qwen3.8, the app can reuse Qwen3.8 while it’s running. An unchecked model is ignored. The server handles loading. The app never sends an unload command.

**Test model** tries the current selection with a short sample and shows the requested model. **Save** keeps the choices for this profile. Turning reuse off keeps your checkmarks.

**oMLX setup tip.** A server may list installed models without a key but require one for loaded status. If the status check fails, the app requests the default. Enter the provider’s API key in the profile and test again. The activity log records the requested model.

![Local model setup with a default and a checked alternative](img/guide/models.png)

## Setup skill

In the extracted ZIP, open **macemailagent-setup/SKILL.md** and share that one document with your agent. In the source tree, the file is **skills/macemailagent-setup/SKILL.md**. You can use it again to add an account or change a model. The agent checks the proposed changes, then applies them through the app’s command line. Existing profiles get a private backup.

If you already have a complete settings file, choose **Settings → Import**, review the draft and click **Save**. Test the mailbox and model connections separately.

## Privacy and recovery

### Find your files

Open **Settings → Activity log**. The first card shows the current log size, refreshed every two seconds. Click either path to select the file in Finder. You can also click **Log** in the log panel to reveal the log. If the file hasn’t been created yet, Finder opens its folder.

![Activity log with the current size, clickable log and settings paths, retention and event filters](img/guide/activity.png)

- **settings.json** contains the saved configuration. Use Settings or the setup skill to make changes. For a portable copy, choose **Export**.
- **logs/macemailagent.log** records the events you enable. Set the maximum size below the file links. The app removes older entries when the log exceeds the limit.
- **mailstore.sqlite3** holds cached mail and learning data. Leave its `-wal` and `-shm` companion files in place. Quit the app before copying the whole profile for a backup.

### Protect your data

- **Settings exports include passwords, API keys and tokens.** Keep exports and backups private. The app stores local data under `~/Library/Application Support/MacEmailAgent/`. The JSON settings, SQLite cache, attachments, logs and Telegram outbox can contain personal information. A failed Telegram delivery may be recorded in the local outbox. The app does not automatically resend outbox entries.
- Keep TLS certificate verification enabled. A certificate error can indicate the wrong server. Check the hostname and certificate with the provider. The ignore-errors setting affects all mail accounts.
- The model endpoint must use loopback. Guardrails filter model input. They leave the source message intact.
- If the model fails, check **Providers & models → Test model**, then retry **Run agent now**. Sync and reading remain available. If a move reports a missing COPYUID, inspect both folders before retrying. The server may already have copied the message.

### Permanent deletion

- Click **Empty Trash & Junk…** below the mailbox list to review Trash, Junk and Spam across all IMAP accounts together. Check the folder names, server counts and any skipped folders. **Delete Permanently** removes the listed messages, including hidden and server-only mail, without learning. Cancel is the default. Folders stay in place. A folder that changes during confirmation is skipped. Other confirmed folders can still be emptied. Sync before retrying skipped folders. This action requires UID EXPUNGE and is available only in the Mac app.
- Right-click an IMAP folder and choose **Delete All Messages…**. Check the account, folder and server count. Confirmation permanently removes all messages, including hidden and unsynced mail, without moving them to Trash. The folder stays. Cancel is the default. This manual action requires UID EXPUNGE and is unavailable to the agent.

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

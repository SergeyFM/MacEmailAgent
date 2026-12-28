---
name: macemailagent-setup
description: Guide a new MacEmailAgent user through installation, mailbox and local model setup, a controlled first review, and troubleshooting on macOS.
---

# Set up MacEmailAgent

Work one step at a time. Ask which mail provider and local model server the user has. Let the user enter passwords, app passwords, OAuth credentials and keys directly in the app. Never ask them to paste secrets or export their settings into chat.

1. On an Apple silicon Mac with macOS 14 or newer, unzip the release, quit any older copy, move MacEmailAgent.app to Applications and open it. The envelope in the menu bar reopens the window. Existing settings are preserved. Skip importing the example file because importing replaces configuration.
2. Keep the timer off. In **Settings → Mailboxes → Add mailbox**, enter the full email address and incoming server. Use the provider's IMAP settings, usually TLS on port 993. For example, Gmail uses imap.gmail.com. Use an app password if your provider requires one, or choose OAuth2 if required. Leave certificate verification on.
3. Click **Test connection and find folders**. Select the actual Spam or Junk, Trash and Sent folders, each different. Repeat for each account. POP3 has limited folder support and keeps spam locally.
4. Start a local server with an OpenAI-compatible chat model loaded. In **Settings → Local models**, choose a matching profile or **Add model**. The default local address is `http://127.0.0.1:1235/v1`. Change the port if necessary. Click **Find models**, select an installed model and click **Test model**. Profiles do not install models. An external server may receive mail content.
5. For a first review, turn off automatic spam moves and stars under **Agents**. Click **Save**, then **Close**. Click **Sync** to fetch mail. The first sync marks existing mail Done. Select one known message and choose **Request a fresh decision on next run**. Check **Pending** before **Run now**, which processes pending messages across accounts. Review **Show decision history**. Reviews can mark mail Done.
6. In the sidebar, the two-tray icon separates accounts and the full tray combines them. The Mailbox column identifies each source. Moves stay in the original account. A missing destination blocks a mixed selection. The trash icon beside the switch reviews permanent cleanup across accounts. Avoid it during setup.
7. Enable automatic actions only when the user wants them. Use **(learn)** for future preferences and **(once)** for exceptions. Choose the interval and startup behavior under **Sorting & learning**. Closing the window keeps the app running. Quitting stops monitoring.

If login fails, check IMAP access, authentication method, host and port. If no models appear, check that the server is running and the address ends in /v1. If no mail is processed, check Pending, the selected model and the timer. Confirm that folders load and the model test succeeds. Report any unverified steps.

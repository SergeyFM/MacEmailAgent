---
name: macemailagent-setup
description: Set up or update MacEmailAgent directly on macOS using its local command line. Configure mailboxes, local models, reading preferences and automation.
---

# Set up MacEmailAgent

These instructions work with any agent that can run local commands on the user's Mac. No skill installation, screen control, UI scripting or manual settings import is needed. Apply the requested changes yourself. Do not start a mail sync, classification pass or alert test as part of setup.

## Gather the essentials

1. Locate the user's MacEmailAgent.app in Applications, the extracted release or the project's build directory. Use its Contents/MacOS/MacEmailAgent executable. Direct setup requires version 0.42.0 or later. Check the bundle version before invoking it. Ensure MEA_TEST_ROOT is unset for live setup.
2. Ask only for missing choices such as mail provider, username, server, authentication method, folder names and local model. Use an authorized private source such as the user's password manager for credentials. Keep secrets out of chat, command arguments, printed output and logs. If a secret is unavailable, explain what remains to be entered in Settings. Never invent credentials or claim a connection was verified.
3. For an existing installation, look up only the necessary nonsecret fields such as account IDs and model profile IDs from ~/Library/Application Support/MacEmailAgent/settings.json using a local script. Do not print the profile. Match existing IDs exactly. For a first installation the app supplies its own defaults.

## Send only requested changes

For a custom mailbox color, include `mailboxColor` in the account entry as a six-digit hex value such as `#739780`. Omit it to preserve the existing color or assign a muted shade to a new account.

Build a JSON object in memory. Both commands below read it from standard input. Omitted fields keep their values. Entries in accounts and llm.profiles update by id or append if new. Supply a unique stable id for each new entry. Other arrays replace the entire list. Do not send empty lists to remove accounts or models.

This example shows a supervised first setup. Replace the illustrative values and insert the secret from a private source in memory before applying. For subsequent changes omit unrelated sections.

```json
{
  "accounts": [{
    "id": "personal",
    "provider": "imap",
    "host": "imap.example.org",
    "port": 993,
    "useTLS": true,
    "username": "alex@example.org",
    "spamFolderName": "Junk",
    "trashFolderName": "Trash",
    "sentFolderName": "Sent"
  }],
  "llm": {
    "profiles": [{
      "id": "local",
      "name": "Local model",
      "baseURL": "http://127.0.0.1:1235/v1",
      "model": "exact-installed-model-id"
    }],
    "activeProfileID": "local",
    "autoRun": false,
    "timerStart": "off"
  },
  "prompts": {"moveSpam": false, "applyStars": false},
  "readingViewMode": "htmlLocal"
}
```

- Use password for an app password. For OAuth2 set authMethod to oauth2 and supply oauth2TokenURL, oauth2ClientID, oauth2RefreshToken and any required oauth2ClientSecret and oauth2Scope. Keep certificate verification enabled. Confirm distinct IMAP folder names. POP3 typically uses port 995 with TLS and stores moves and stars locally.
- Each provider is an entry in llm.profiles. The `model` field is its default. Set `reasoningByModel` to a map of exact IDs to supported effort names, preserving other entries when replacing the map. Use low for Qwen4 Splash’s medium equivalent and medium for Qwen3.8 Splash. Set `allowedModelIDs` to additional approved chat IDs and `preferLoadedModel` to true only when requested. False always uses the default. Loaded status may require an oMLX API key even when discovery works.
- If discovery is needed, query the selected loopback server's /models without following redirects and use the exact installed ID. Changing a server must not transfer its saved API key to another endpoint. Use a fresh profile or supply the correct apiKey explicitly.
- Keep automation off for a supervised first review. Use llm.agentTickSeconds for the interval (10–600). The reading modes are htmlLocal, text, htmlMedia and fullWeb. The latter two load remote content. Use uiLayout.unifiedMailboxes for combined folders.

## Apply directly

Use a local subprocess with piped input. For example, in Python with the executable path in binary and the requested settings in changes:

```python
import json, subprocess
payload = json.dumps(changes).encode()
subprocess.run([binary, "--check-config"], input=payload, check=True)
# After a successful check and a normal quit of the app if running:
subprocess.run([binary, "--configure"], input=payload, check=True)
```

Check is offline and writes nothing. If the app is running, request a normal quit with macOS application lifecycle APIs and wait for it to exit before applying. Respect unsaved edits and cancellation. Never force-quit. Restore the previously running bundle after configuration. The app automatically saves a private backup of an existing profile.

Verify the fields changed using a local comparison without printing secrets. Report what was applied and what still needs connection testing. If local command execution is unavailable, explain that limitation. Never switch to screen use.

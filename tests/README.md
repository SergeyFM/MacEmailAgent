# Verification

Build with `./build.sh` from the repository root. Use a macOS GUI session for interactive checks. The local fixtures contain synthetic accounts only.

## Local purpose comparison

With a model available on the default loopback server, run the optional synthetic test below. It checks two unrelated senders after compaction with 30 rejected messages for each kept message.

```sh
swiftc -j 6 Sources/Modules/*.swift Sources/UI/*.swift Sources/AppDelegate.swift tests/PurposeLearning.swift -lsqlite3 -o build/purpose-test
build/purpose-test "$MODEL_ID"
```

## Headless checks

```sh
build/MacEmailAgent.app/Contents/MacOS/MacEmailAgent --selftest
bash tests/settings-cli.sh
bash tools/run-smoke.sh
```

The self-test checks initialization. The CLI test uses a temporary profile to check read-only validation, rejection of duplicate IDs, replacement, backup contents and private file permissions. Smoke starts loopback IMAP, POP3, OAuth, model and Telegram services on ports 19930–19932 and 19935–19936. It prints a JSON result path in a fresh temporary directory. MacEmailAgent does not send email. Run one suite at a time. Each run uses its own log, fixture and results directory. The test refuses occupied ports. It checks queue retries, scoped moves and feedback, stable IDs, Unicode search, attachment isolation, outage alerts and failed reporting. The Telegram mock replays updates and mixes owner requests with group, stale, forwarded and unauthorized messages. The suite counts IMAP Inbox examinations for literal /check requests from both chat inputs, verifies the arrival count, checks bidirectional mirroring and opt-out, then exercises mailbox counts, manual processing with the timer off, starring, unstarring and both directions of spam moves.

## Settings and mail reader checks

Run `python3 tests/reading-modes.py` from the repository root in a macOS GUI session. It uses a temporary loopback HTTP server to record requests while one WebKit view switches between all four modes. It checks offline blocking independently of markup cleanup, embedded data images, HTML-only text extraction and remote resource requests.

Run `bash tests/settings-flows.sh` with the bundled mock server. It verifies provider selection, the default model, checked alternatives and per-model reasoning. The test drives AppKit controls in a private settings directory. It queries the real local model list and uses temporary IMAP, model and Telegram mocks on ports 29930, 29931 and 29932. It verifies selection, persistence, draft handling and no Telegram sends during setup. A separate animation test uses mock services to check that the Sync button, Agent Chat and Telegram each show rotating toolbar frames during manual sync and restore the message count afterward. It also drives the main controller with a synthetic mailbox to exercise Trash discovery, combined filters, selection removal, the history action, live flag changes and multi-row drag identity. A windowless mouse-down checks that a drag starts with the entire selection. Two-message menu tests check Attention star feedback, animation, completion counts and separate lessons for moves to and from Spam. It sends no system-wide clicks or keystrokes.

## GUI checks

Quit any open MacEmailAgent window and process before desktop automation. The harness refuses to start alongside another instance. It checks the frontmost PID and window under the pointer before simulated clicks and drags.

```sh
bash tests/run-tests.sh
bash tests/cases/29_background.sh
```

Run the commands separately. The suite uses Accessibility, synthetic mouse events and the active desktop. Allow the test helpers to control the UI. Leave the desktop idle. The runner compiles the helper binaries and reports results under tests/results/. Each case creates a new temporary MEA_TEST_ROOT. The app and assertions must use the same path. Do not copy a personal database or settings export into tests/fixtures/.

Key cases cover clean startup (28), fixture isolation (22), bulk drag (24), menu learning (25), Sync versus Run (26), correction with pending mail (27), the closed-window timer and report (29), and forced stop during a delayed response (30). Case 17 exercises a large Inbox and may take several minutes. Case 19 inspects the actual guarded model request.

## Optional read-only live preview

```sh
bash tests/live-preview.sh ACCOUNT_ID
```

Select Qwen4 Splash in the app and use a configured TLS IMAP account ID. The preview also exercises synthetic ordinary, important and spam messages. The script compiles an isolated Swift entry point, reads the saved credentials, examines Inbox, caches one header and exercises the reader’s body download through PEEK. It runs the guarded classifier against local Qwen4 Splash, prints the count and verdict and removes the scratch context. It does not apply the verdict, send alerts or change message flags. It inherits the configured mail certificate policy. Resolve certificate warnings with the provider before routine use.

## Read-only folder audit

Run `bash tests/folder-audit.sh ACCOUNT_ID` for a configured TLS IMAP account. It copies the local cache to a private temporary directory, runs two header syncs there and compares active UIDs in every selectable folder against the server. It honors the Inbox history limit. A second fetch or a mismatch fails the check. New mail arriving during the audit can cause a mismatch. The script removes the snapshot on exit. It uses the saved TLS policy and does not run the agent.

## Manual acceptance

Use synthetic mail for actions that change a mailbox. Check notification delivery and navigation, Stop cancellation and confirmation, the next timer interval after Stop, a graceful stop during transfer, once versus learn after reopening, two accounts with overlapping UIDs and recovery after a failed connection. Record observed outcomes and limitations in [STATUS.md](../STATUS.md).

## Address columns and distribution

The settings flow checks the saved column order, quoted recipient names, multiple addresses, both switches and persistence. Smoke checks standard IMAP envelopes, summary generation, move learning boundaries and scoped permanent deletion in the mock mailbox. To reproduce the six documentation screenshots run `bash tests/guide.sh` with Screen Recording access. This opens a temporary demo containing only synthetic messages. It captures the separate and unified mailboxes, model settings, agents, scheduled reports and Activity log. The demo displays the standard profile paths without opening those files. Run `swift tools/guide_graphics.swift` next to render the annotated overview and report comparison. The sorting illustration is maintained separately.

Run `python3 tools/release.py` after rebuilding and regenerating the HTML. The packaging check verifies the extracted signature, ZIP layout, executable permissions and embedded guide images. The repository excludes captured personal screens, caches and test results.

## Unified mailboxes

Run `bash tests/unified-mailboxes.sh` in a macOS GUI session. It drives AppKit controls in a temporary profile with two loopback IMAP fixtures on ports 31941 and 31942. It checks matching UIDs, localized folder roles, search, mode switching, safe mixed selections, drag and drop, Delete, server destinations and first-use POP3 spam filing.


## Reports, alerts and chat

Run `bash tools/run-smoke.sh` after building. The mock services exercise the chat shortcuts, report counters, message IDs after Spam moves, and delayed failure and recovery notices. The alert checks use simulated timestamps. Run `bash tests/cases/21_log_panel_fits.sh` to check that reopening chat shows the newest message and refreshing preserves a manual scroll position.

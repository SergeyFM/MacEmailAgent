# Source and maintainers

[MIT license](LICENSE)

| Developer | Role | Model | Harness |
| --- | --- | --- | --- |
| Project maintainer | Product owner and developer | Human | macOS |
| First development phase | Implementation | Qwen4-35B-A3B oQ6e | Hermes Agent |
| Second development phase | Implementation | Qwen 3.8 27B 8-bit | Hermes Agent |
| Codex phase | Implementation and releases | Astra per maintainer, individual run IDs vary | Codex desktop |

See [development history](STATUS.md) for the model changes, recovered Hermes milestones and limits of the attribution.

## Code map

- `Sources/main.swift` selects AppKit, offline settings validation or import, self-test or smoke mode. `AppDelegate.swift` owns the window, application menu, menu-bar item and notification routing.
- `Sources/UI/` contains the mail browser, reader, settings, log and chat. `Sources/Modules/AppContext.swift` connects the services.
- `SyncEngine` coordinates IMAP and POP3. `MailStore` owns SQLite and FTS. `TaskQueue` persists pending work. `AgentLoop` schedules passes and applies decisions. `Guardrails`, `LearningStore`, `Classifiers` and `LLMClient` prepare and evaluate local model requests.
- `AdaptiveLearning` ranks examples, detects mixed feedback and compacts patterns. `LearningInspector` shows each agent’s evidence and prompts. `tests/PurposeLearning.swift` exercises the comparison with a real local model and synthetic mail.
- MacEmailAgent does not send email. `Notifier`, `Telegram` and `DailyReport` handle alerts. `LogStore` manages the rolling event log.
- `build.sh` compiles the Swift sources, stages the bundle, copies Info.plist and the icon, signs and installs into build/. Inspect the resulting signature before distribution.

## Maintenance

Keep [SPEC.md](SPEC.md) current, [STATUS.md](STATUS.md) accurate and real data out of source control. Build and verify with [tests/README.md](tests/README.md). Regenerate README.html with `uv run --with markdown python tools/readme_html.py`. Run `bash tests/guide.sh` to capture both synthetic mailbox views and four settings pages. Run `swift tools/guide_graphics.swift` to refresh both generated graphics, then regenerate the offline HTML. Check the images before publishing. Keep old screenshots, machine notes, local profiles and run outputs out of Git.

For a privacy-preserving local release, run `SIGNING_ID=- ./build.sh`, regenerate the HTML guide and run `python3 tools/release.py`. The app uses the bundle identifier `org.macemailagent.desktop`. macOS may request permissions again. Application Support remains at the same location.

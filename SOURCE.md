# Source and maintainers

[MIT license](LICENSE)

| Developer | Role | Model | Harness |
| --- | --- | --- | --- |
| Project maintainer | Product owner and developer | Human | macOS |
| Hermes Agent | Developer | Unspecified | Hermes |
| OpenAI Codex | Developer | GPT-6 | OpenAI Codex desktop |

## Code map

- `Sources/main.swift` selects AppKit, self-test or smoke mode. `AppDelegate.swift` owns the window, application menu, menu-bar item and notification routing.
- `Sources/UI/` contains the mail browser, reader, settings, log and chat. `Sources/Modules/AppContext.swift` connects the services.
- `SyncEngine` coordinates IMAP and POP3. `MailStore` owns SQLite and FTS. `TaskQueue` persists pending work. `AgentLoop` schedules passes and applies decisions. `Guardrails`, `LearningStore`, `Classifiers` and `LLMClient` prepare and evaluate local model requests.
- `AdaptiveLearning` ranks examples, detects mixed feedback and compacts patterns. `LearningInspector` shows each agent’s evidence and prompts. `tests/PurposeLearning.swift` exercises the comparison with a real local model and synthetic mail.
- MacEmailAgent does not send email. `Notifier`, `Telegram` and `DailyReport` handle alerts. `LogStore` manages the rolling event log.
- `build.sh` compiles the Swift sources, stages the bundle, copies Info.plist and the icon, signs and installs into build/. Inspect the resulting signature before distribution.

## Maintenance

Keep [SPEC.md](SPEC.md) current, [STATUS.md](STATUS.md) accurate and real data out of source control. Build and verify with [tests/README.md](tests/README.md). Regenerate README.html with `uv run --with markdown python tools/readme_html.py`. Run `bash tests/guide.sh` to capture the synthetic main and model windows. Check the images before publishing. The annotated overview is an illustration based on the demo window. Keep old screenshots, machine notes, local profiles and run outputs out of Git.

For a privacy-preserving local release, run `SIGNING_ID=- ./build.sh`, regenerate the HTML guide and run `python3 tools/release.py`. The app uses the bundle identifier `org.macemailagent.desktop`. macOS may request permissions again. Application Support remains at the same location.

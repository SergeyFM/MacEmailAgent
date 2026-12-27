# MacEmailAgent 0.29.0

Developer · GPT-6 using OpenAI Codex desktop

The Apple silicon build includes independent address switches for From and To, existing-layout migration and standard IMAP recipient parsing. The guide uses a synthetic profile. The release script packages an ad-hoc signed application, an example configuration and the offline guide.

## Verification

196 smoke checks and 39 AppKit checks passed. Coverage includes confirmation and cancellation in a mock folder, ordinary moves, cross-account rejection, Inbox summaries, recipient text and saved column preferences. The model picker used a local oMLX list. The guide captures use fictional mail. No destructive operation was tested on a live mailbox.

The extracted ZIP passed signature verification. The build is not notarized. The complete interactive desktop suite and the optional live mailbox audits were not run for this release. See [the verification guide](tests/README.md).

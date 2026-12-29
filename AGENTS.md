# WhisperLocal iOS

## Git Commit & PR Guidelines
- NEVER commit and push without asking the user first - always ask "do we need to commit and push at the moment?" before executing git commit or git push commands, unless the user explicitly invokes `$pr` or `$prcdx`
- Treat `$pr` and `$prcdx` as explicit approval to create a branch if needed, commit, push, and open the PR without separate confirmation
- When user asks to commit/push, ALWAYS run `git status` first instead of relying on chat context — files may have been modified externally
- When opening a PR, use `$prcdx` in Codex. In Claude Code, use `/pr`.

## Development

- See README.md for the simulator and unsigned device build commands.
- Use Swift 6 concurrency checks. Keep UIKit and SwiftUI operations on the main actor.
- App/Core contains the port of the macOS inference pipeline. Keep its regression tests in Tests.
- Run the simulator tests after changes. Report skipped speech tests separately.
- Only the app captures audio and loads models. Keep the keyboard read-only and preserve the short lifetime of the shared result.
- Never log recordings or transcripts. Do not commit credentials, audio, personal settings or models.
- Preserve both MIT license files. No App Store or upstream deployment is configured for this fork.

# Contributing to Everby

Thanks for helping improve Everby. This is a native macOS Swift app, and the
smallest focused change is usually the easiest to review and maintain.

## Before opening a pull request

1. Create a branch from the latest default branch.
2. Keep unrelated formatting and refactors out of the change.
3. Run `swift run EverbySmokeTests`.
4. Explain the behavior change and how you verified it in the pull request.

## Local data and secrets

Do not commit an OpenRouter key, `~/.everby/everby.json`, Keychain data, logs,
or any personal transcript/memory export. `LocalSecrets.swift` intentionally
contains an empty build-time key template; leave it empty in contributions.

## Product direction

Everby is intentionally a calm, chat-first companion. Please avoid adding task
boards, streaks, dashboards, or gamification without first discussing the
product change in an issue.

# Security policy

## Reporting a vulnerability

Please do not open a public issue for a suspected vulnerability. Use GitHub's
[private vulnerability reporting](https://github.com/sathwik-mamidi/Everby/security/advisories/new)
and include reproduction steps, the affected macOS version, and the expected
impact. Do not attach real API keys, conversation history, reminders, or memory
exports; use synthetic examples instead.

Security fixes are applied to the latest code on the default branch. Everby is
an early-stage project and does not currently maintain supported release lines.

## Security boundaries

- Everby stores conversations and long-term memory locally on the Mac.
- OpenRouter requests send the conversation context needed to produce a reply
  to the configured model provider.
- Notification previews can reveal message content on a locked or shared Mac;
  users should configure macOS notification privacy for their environment.
- Everby is an accountability companion, not medical or emergency software.

# Technical Decision

## Decision

Build Everby as a native macOS app using Swift and AppKit.

The current product surface is a normal Dock app with a persistent chat window, native notifications, inline notification replies, local storage, wake detection, and login-start support. Earlier menu-bar-first behavior was removed because it made the app feel like a utility instead of an ongoing companion.

## Product Rationale

The strongest product requirement is not a complex frontend. The strongest requirement is presence.

Everby needs to:

- be easy to reopen and talk to at any time,
- keep previous conversations visible,
- send native macOS notifications,
- support direct replies from notifications,
- react when the Mac wakes,
- remember commitments and durable context,
- schedule local reminders,
- restart at login,
- feel small enough to dogfood every day.

These are native operating-system behaviors. A Swift/AppKit app is the smallest practical implementation that can validate the core daily loop without carrying Electron, Chromium, Node, or a web runtime.

## Current Architecture

### App Layer

The executable target is `Everby`.

Main app behavior lives in:

```text
Sources/EverbyApp/main.swift
```

The app delegate owns:

- app launch and shutdown,
- normal macOS activation policy,
- app menu setup,
- notification registration,
- scheduled check-in timer,
- wake detection,
- opening and reusing the chat window,
- notification response handling.

The app is launched as a regular macOS app, not as `LSUIElement`, so it appears in the Dock and app switcher.

### Chat UI

The primary user interface lives in:

```text
Sources/EverbyApp/ChatWindowController.swift
```

The UI is an AppKit chat surface:

- centered normal window,
- header with logo and context summary,
- persistent conversation history,
- left/right message bubbles,
- text composer,
- visible typing state.

The chat window is the primary product. Scheduled prompts, reminders, and notification replies all flow back into this same conversation.

### Notifications

Notifications use `UserNotifications`.

The app supports:

- scheduled check-ins,
- wake check-ins,
- reminder notifications,
- test notifications,
- inline text replies through `UNTextInputNotificationAction`.

When a user replies from a notification, the response is processed by the same chat pipeline and saved into local history.

### Local State

Local persistence is implemented in:

```text
Sources/EverbyCore/EverbyStore.swift
```

State is stored as JSON at:

```text
~/.everby/everby.json
```

The store currently persists:

- settings,
- chat messages,
- check-ins,
- commitments,
- memories,
- conversation digests,
- daily digests,
- weekly digests,
- reminders,
- notification logs.

This is appropriate for a single-user MVP. SQLite should be considered only after history querying, search, or migrations become genuinely painful.

Memory is intentionally layered:

- `ChatMessage` stores the complete transcript.
- `ConversationDigest` stores a compact summary of one active conversation window, usually a cluster of messages close together in time.
- `DailyDigest` stores the rolling summary, highlights, and open loops for one day.
- `WeeklyDigest` stores recurring themes and open loops when the model has enough signal.
- `Memory` stores durable long-term facts worth carrying across days and weeks.

This lets the LLM receive enough context to ask grounded questions without replaying the entire transcript on every request.

### AI Layer

Model interaction lives in:

```text
Sources/EverbyApp/OpenRouterCheckInService.swift
```

The app uses OpenRouter chat completions with a configurable primary model and optional backup model. Provider routing now defaults to OpenRouter's automatic routing with supplier fallbacks enabled; Preferences can optionally pin a preferred provider.

```text
default model: deepseek/deepseek-v4-pro
backup model: openai/gpt-5.6-terra
provider: automatic unless configured
provider fallbacks: enabled by default
```

The OpenRouter call exposes local function tools:

- `schedule_reminder`
- `save_commitment`
- `update_commitment`
- `save_memory`
- `update_memory`
- `save_checkin_summary`
- `save_conversation_summary`
- `save_daily_summary`
- `save_weekly_summary`

The model does not execute these tools directly. It requests tool calls, the app executes them locally, and then sends tool results back to the model.

The request enables model reasoning with:

```text
reasoning.effort: high
reasoning.exclude: true
```

This allows supported OpenRouter models to spend reasoning tokens internally without returning chain-of-thought text to the app.

The prompt asks the model to behave like a quiet reflective companion rather than an interviewer. Questions are optional. Direct questions are answered first, long updates are synthesized rather than repeated, cross-day observations require visible evidence, and accountability references are used once without guilt or repeated chasing.

### Conversation Pacing

Curiosity is not unlimited. The app computes a local pacing context before each model response in:

```text
Sources/EverbyCore/ConversationPacing.swift
```

The pacing context considers:

- current conversation duration,
- number of user messages in the active session,
- number of assistant follow-up questions already asked,
- latest user response length,
- recent short or low-signal replies,
- late-night timing,
- closing cues such as tired, bed, sleep, tomorrow, later, wrap up, and time-boxed energy.

The model receives one of three modes:

- `continue`: the user appears engaged; one grounded follow-up is allowed.
- `offer_choice`: the app should taper and ask only whether to continue now or pick it up later.
- `close`: the app should end warmly with no question.

`OpenRouterCheckInService` also enforces this after generation. If the pacing mode is `close` and the model still asks a question, the app removes question sentences or falls back to a short closing line.

If a provider is unavailable, OpenRouter can route the same model through another supplier. If the primary model still fails and a backup model is configured, Everby tries that model before falling back to an honest saved-locally response. Preferences can test the selected routing before saving and identifies the model that successfully responded.

### Compatibility Note

Some persisted setting names still contain `gemini`, for example `geminiModel` and `geminiApiKey`. These names are retained only to avoid breaking existing local JSON state. Runtime behavior is OpenRouter-based.

## What Changed From The Original Direction

The initial docs suggested an Electron app and voice-first AI interactions. During MVP development, the implementation shifted in three ways.

First, native macOS was chosen over Electron because notifications, wake events, login behavior, and app identity are the core system integrations.

Second, the app moved away from a menu-bar-first design. The menu-bar version made the experience feel hidden and clunky. The current app behaves more like a messaging app: open it, talk anytime, and let notifications pull the user back when useful.

Third, voice was deferred. Text is enough to validate the accountability loop first. Voice should be added only after the text companion proves useful over repeated daily use.

## Current Validation Goal

The app should answer one MVP question:

```text
Will the user keep talking to a quiet accountability companion over multiple days because the check-ins are useful?
```

The current build validates:

- whether the chat surface feels accessible,
- whether scheduled prompts are useful,
- whether notification replies reduce friction,
- whether memory and commitments make future prompts better,
- whether reminders created through natural language are reliable,
- whether the product remains calm rather than becoming a noisy task app.

## Engineering Tradeoffs

### Kept Simple

- JSON persistence instead of SQLite.
- AppKit views instead of SwiftUI.
- Manual app bundle script instead of a full Xcode project.
- Local tool execution instead of a backend.
- Single-user local storage.

### Known Risks

- API key storage is not production-grade yet.
- A bad or incompatible primary and backup model configuration can still leave Everby in local-only fallback mode.
- JSON state will become awkward if history search or migrations grow.
- The legacy unused one-shot check-in controller still exists in code.
- UI polish is good enough for dogfooding, not final product quality.
- Memory summarization depends on model tool calls; if the model fails, the app saves a simpler local fallback summary.
- Conversation pacing is heuristic. It should be tuned through dogfooding because the correct close/continue boundary is product-critical.

## Upgrade Path

1. Add per-model cost and latency visibility before wider distribution.
2. Replace legacy `gemini*` setting names with OpenRouter names through a small migration.
3. Remove unused old check-in UI code.
4. Add digest review/editing controls alongside the durable-memory controls.
5. Add optional voice input after the text loop is validated.
6. Move persistence from JSON to SQLite only when needed.
7. Consider iOS only if the macOS dogfood loop proves valuable.

# Tanks

A personal macOS menu-bar app showing remaining subscription allowance across Claude Code, OpenAI
Codex and Cursor, for two accounts each, with a projection to the end of every allowance window and
an advisor that says when to move load to the other account.

**Tanks is a fork of [OpenUsage](https://github.com/robinebers/openusage) by Robin Ebers and is
not the official OpenUsage.** The provider clients, auth stores and app shell come from OpenUsage
(MIT); the OpenUsage name, logo and branding are not used here per its
[trademark policy](TRADEMARK.md). What Tanks changes: a fixed 1040×600 six-account dashboard with
horizontal tanks and projected usage, a compact menu-bar strip, second-account credential sources
(parked Claude keychain items, a second Codex `auth.json`, the Cursor Admin API), 60-second polling (Claude 120 s, idle accounts 10 min),
switch-now alerts, and no update feed, telemetry or iCloud sync.

Design, mocks and the survey of alternatives: [docs/tanks/design.md](docs/tanks/design.md).

## Build

Swift 6.2+ from Command Line Tools is enough; no Xcode project.

```sh
script/build_and_run.sh          # build, stage dist/Tanks.app, sign, launch
script/build_and_run.sh build    # build and stage only
```

Requires macOS 15 (Sequoia) or later. The upstream XCTest suite needs Xcode's XCTest framework,
which Command Line Tools do not ship; `swift test` runs only with Xcode installed.

## Upstream

OpenUsage's original README, provider docs and architecture notes are under [docs/](docs/); they
describe the inherited code and remain accurate for the provider layer.

- **[Claude](docs/providers.md#claude)**: session, weekly, model limits, extra usage (Enterprise spend), rate-limit resets
- **[ChatGPT](docs/providers.md#chatgpt)**: session, weekly, Spark, extra usage, credit limit, rate-limit resets, daily tokens
- **[Grok Build](docs/providers.md#grok-build)**: total usage, model usage, extra usage, requests, credits, daily spend and tokens
- **[Amp](docs/providers.md#amp)**: agent usage, orb hours, Amp Free, credits
- **[Antigravity](docs/providers.md#antigravity)**: Gemini, Argon, and Claude/GPT limits via `agy` 1.5.22 or later.
  Manual refreshes reuse each account's private CLI profile.
- **[Copilot](docs/providers.md#copilot)**: credits, extra usage, chat, completions, organization billing, GitHub Enterprise on GHE.com
- **[Devin](docs/providers.md#devin)**: daily and weekly quota, extra usage
- **[Grok](docs/providers.md#grok)**: weekly limit, extra usage
- **[Muse Code](docs/providers.md#muse-code)**: session, weekly
- **[Ollama](docs/providers.md#ollama)**: session, weekly, monthly, extra usage, daily usage and tokens
- **[OpenCode](docs/providers.md#opencode)**: session, weekly, monthly via Console sign-in or a Go API key
- **[OpenRouter](docs/providers.md#openrouter)**: balance, spend, key limit, budget
- **[Z.ai](docs/providers.md#zai)**: session, weekly, web searches, rate-limit resets
- **[CLIProxyAPI hubs](docs/cliproxyapi.md)**: every Claude, ChatGPT, Devin, and Grok login on
  a [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) server

## Upstream watch

`.github/workflows/upstream_watch.yml` runs twice a week on GitHub and opens an assigned issue when robinebers/openusage publishes a stable release newer than `.upstream-release`. After rebasing the fork, set that file to the new tag; the issue closes itself on the next run.

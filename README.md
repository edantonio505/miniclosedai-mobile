# MiniClosedAI Mobile

A Flutter phone app for talking to the bots you've already created in
[MiniClosedAI](../miniclosedai). The server stays the backend; this is just a frontend for it.

Scope is deliberately narrow — **bot interaction only**. Listing bots, chatting with them, and
talking to them by voice. Creating bots, managing backends, evals, knowledge and apps all stay in
the web UI.

## What it does

- **Bot list** — every bot on your server, with its avatar and model.
- **Text chat** — streaming replies, token by token, with full conversation history.
- **Push-to-talk** — hold the mic, speak, release. The server transcribes, the bot answers, and the
  reply is spoken back to you.
- **Live call** — a real WebRTC call with the bot. Talk, it listens, it talks back.
- **Settings** — point the app at your server by IP and port. No rebuild needed to switch servers.

Every bot's model, system prompt, sampling parameters and voice are whatever the Bots page saved.
The app never sends any of them — it sends content, the server applies the config. That's what makes
"connect automatically to the bot set in the bots page" work.

## Setup

**This repo is source-only.** There is no `android/` or `ios/` folder yet, and none of it has been
compiled. Start with **[PLATFORM_SETUP.md](./PLATFORM_SETUP.md)** — it walks through `flutter create`,
the platform permissions that must be added by hand, and the order to test things in.

Short version:

```bash
git add -A && git commit -m "before flutter create"
flutter create --project-name miniclosedai_mobile --org com.example.miniclosedai \
               --platforms=android,ios .
rm test/widget_test.dart
# …then the manifest / build.gradle / Info.plist edits in PLATFORM_SETUP.md
flutter pub get && flutter analyze && flutter test
flutter run
```

Expect a batch of analyzer errors on the first pass and fix them mechanically — see
PLATFORM_SETUP.md §5 for why, and which three files are most likely to need real fixes.

## Connecting to your server

Install the app, open **Settings**, and enter your MiniClosedAI host and port (default `8095`).

- **Allow self-signed certificates** is on by default — MiniClosedAI's `dev.sh` serves HTTPS with a
  self-signed cert, and the phone will usually be connecting by an IP the cert doesn't cover.
- **API token** is optional. MiniClosedAI's auth is opt-in and runs in "grace mode", so
  unauthenticated requests still succeed — they just get logged as connections needing attention.
  If your server has auth enabled, paste the token from Settings → Security so you stay clean.
- **Test connection** tells you specifically what's wrong: unreachable host, TLS rejected, wrong
  scheme for the port, or reachable-but-not-MiniClosedAI.

## Architecture

See [CLAUDE.md](./CLAUDE.md) for the server API contract and the reasoning behind the client design
— the transport choice, the SSE parser, how streaming state is managed, and the edge cases
(409 conflicts, in-flight replies, raw PCM audio) that drive most of the non-obvious code.

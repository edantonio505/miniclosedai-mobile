# Platform setup — run this before your first build

This repo contains **hand-written Dart source only**. There is no `android/`, no `ios/`, no
`.metadata`, and nothing here has ever been compiled — the machine it was written on has no Flutter
SDK. Everything below is the one-time bootstrap to turn it into a buildable app.

Work through it in order. Steps 1–3 generate the platform folders; step 4 is the part people skip
and then lose an evening to.

---

## 1. Commit first

```bash
git add -A && git commit -m "Hand-written Flutter source before flutter create"
```

`flutter create` renders its template with `overwriteExisting: false`, so it *should* leave every
file we authored alone. Committing first means `git status` afterwards proves it rather than
assuming it.

## 2. Generate the platform folders

```bash
flutter create --project-name miniclosedai_mobile --org com.example.miniclosedai \
               --platforms=android,ios .
```

Two things that will bite if you shorten this command:

- **`--project-name` is mandatory.** The directory is `miniclosedai-mobile`, and a hyphen is
  illegal in a Dart package name. Without the flag `flutter create` derives the name from the
  directory and fails.
- **`--platforms=android,ios`** keeps it from generating `web/`, `linux/`, `macos/` and `windows/`.
  We don't want them: `dart:io HttpClient` and `flutter_webrtc` don't work on Flutter Web anyway.

## 3. Verify nothing was clobbered

```bash
git status          # should show only NEW files: android/ ios/ .metadata test/widget_test.dart
git diff            # should be empty
rm test/widget_test.dart
```

That generated `widget_test.dart` references a `MyApp` class that doesn't exist in this project, so
`flutter test` fails on it. Delete it — our real suites live beside it in `test/`.

If `git diff` is *not* empty, `git checkout -- <file>` whatever it touched.

## 4. Manual platform edits

### `android/app/src/main/AndroidManifest.xml`

Inside `<manifest>`, above `<application>`:

```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.RECORD_AUDIO"/>
<uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30"/>
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT"/>
```

**On-device speech recognition** also needs this, as a direct child of `<manifest>` (a sibling of
`<application>`, *not* inside it). Android 11+ hides the speech service from apps that don't declare
it, and `speech_to_text` then reports "not available" with no error:

```xml
<queries>
  <intent>
    <action android:name="android.speech.RecognitionService" />
  </intent>
</queries>
```

> **`INTERNET` is the one that will waste your time.** Flutter's template declares it only in
> `android/app/src/debug/AndroidManifest.xml` and `.../profile/`. Debug builds work fine; the
> **release APK** then fails every single request with a bare `SocketException` that looks exactly
> like a wrong IP address or a firewall. Put it in `main/`.

**Only if you plan to use an `http://` base URL** (Android 9+ blocks cleartext by default), add to
the `<application>` tag:

```xml
android:usesCleartextTraffic="true"
```

The Settings screen lets you pick `http`, so if you choose it without this edit, every request dies.
A tighter alternative is a `network_security_config.xml` scoped to your LAN subnet.

### `android/app/build.gradle` (or `.kts`)

```groovy
minSdk = 24        // flutter_webrtc floor is 23; the Flutter default may still be 21
compileSdk = 35
```

Set the Java/Kotlin JVM target to 17. A wrong `minSdk` is a hard build failure, not a warning.

### `ios/Runner/Info.plist`

```xml
<key>NSMicrophoneUsageDescription</key>
<string>MiniClosedAI needs the microphone to talk to your bots.</string>
<key>NSSpeechRecognitionUsageDescription</key>
<string>MiniClosedAI transcribes your speech on this device so it can talk to your bots.</string>
```

`NSSpeechRecognitionUsageDescription` is required for on-device transcription. Without it iOS
terminates the app on the first push-to-talk rather than merely denying the permission.

Optionally, if calls should survive backgrounding:

```xml
<key>UIBackgroundModes</key>
<array><string>audio</string><string>voip</string></array>
```

**`NSAppTransportSecurity` is deliberately not listed here.** `dart:io HttpClient` uses Dart's own
BoringSSL rather than `NSURLSession`, so iOS App Transport Security never sees our API traffic —
including the self-signed HTTPS. Add `NSAllowsArbitraryLoads` only if some plugin's *native*
networking needs it later.

### `ios/Podfile`

```ruby
platform :ios, '13.0'
```

Then `cd ios && pod install`.

## 5. Build

```bash
flutter pub get     # resolve version conflicts HERE, before anything else
flutter analyze     # expect a first-pass batch of errors — see below
flutter test        # the pure-logic suites; these must be green before you touch a device
flutter run
```

### About that first `flutter analyze`

This source was written without a compiler. **Expect errors on the first pass.** Fix them
mechanically — a wrong named argument, a renamed enum, a missing `const`. Do not restructure the
code in response to an analyzer error; the architecture was designed against the server's actual
contract and the shape is deliberate.

The three files most likely to need real fixes are the ones that touch plugin APIs written from
memory. Each carries a `// VERIFY:` header naming the package version it was written against:

| File | Package |
|---|---|
| `lib/audio/voice_recorder.dart` | `record` ^5.1.2 — `AudioRecorder()`, `RecordConfig` |
| `lib/audio/pcm_player.dart` | `flutter_pcm_sound` ^3.1.6 — `setup`/`feed`/`setFeedCallback` |
| `lib/state/call_state.dart` | `flutter_webrtc` ^0.12 — `createPeerConnection`, ICE enum names |

If `flutter_pcm_sound` won't resolve or won't build, it is designed to be dropped:

1. Delete the dependency from `pubspec.yaml`.
2. Set `kUseStreamingPcm = false` at the top of `lib/audio/pcm_player.dart`.
3. **Add an audio player** — `just_audio` or `audioplayers` — and play `_tempFile` at the marked
   spot in `WavBufferedSink.finish()`.

Step 3 is not optional. `WavBufferedSink` buffers the reply and writes a correct playable WAV to
the temp directory, but with no plugin at all it has nothing to sound it through — it will write
the file and log the path in debug builds. The fallback removes the *risky* dependency, not the
need for some audio output. You also lose streaming playback: audio starts after the reply
finishes rather than mid-sentence.

If `flutter pub get` can't solve, loosen in this order: `environment.sdk` → drop
`permission_handler` → drop `flutter_pcm_sound`.

## 6. Test on device, in this order

Each stage exercises strictly more of the stack than the last, so a failure tells you where you are:

1. **Settings → Test connection.** Validates transport, the self-signed cert override, and that the
   host/port is right. Nothing else works until this is green.
2. **Bot list.** Validates JSON decoding and avatar data-URL handling.
3. **Text chat.** Validates SSE framing and the streaming lifecycle.
4. **Push-to-talk.** Validates mic capture, multipart upload, and raw-PCM playback.
5. **Call.** Validates WebRTC signalling and media reachability.

## 7. Release build

```bash
flutter build apk --release
```

**Re-run the on-device checks against the release APK.** The missing-`INTERNET` trap from step 4
only manifests in release builds, and debug builds will happily hide it from you.

---

## Known deployment constraint: call audio does not go through the proxy

Everything else in this app talks to exactly one origin — MiniClosedAI on `:8095` — because the
server proxies voice for us. **Live call media is the exception.**

The server is explicit about it (`app.py:4931-4935`): the SDP exchange is proxied, but the actual
RTP/UDP audio flows **directly between the phone and the voice container on `:8090`**. The SDP
answer contains the *voice server's* ICE candidates, not MiniClosedAI's.

So a call can complete signalling perfectly and still have no audio if the phone can't reach the
voice host directly. In practice: the phone must be on the same network as the voice service.
`CallScreen` detects this (connection never reaches `connected`) and says so specifically rather
than showing a generic failure — but no amount of client code can route around it.

STUN (`stun:stun.l.google.com:19302`) needs public internet. On an air-gapped LAN, ICE gathering
simply never produces server-reflexive candidates, which is harmless — host candidates work fine
locally and the 3-second gathering cap fires on schedule. Blank out the STUN field in Settings to
skip the wait entirely.

## Out of scope for v1

CallKit / ConnectionService integration, calls surviving backgrounding or a locked screen, and
audio-focus handling when a real phone call interrupts. The call screen assumes it is foregrounded.

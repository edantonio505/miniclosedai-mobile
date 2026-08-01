// VERIFY: flutter_webrtc ^0.12 API — createPeerConnection, getUserMedia,
// RTCIceGatheringState / RTCPeerConnectionState enum member names, Helper.
//
// Written without a compiler against the browser client's flow in
// /home/edgar/Desktop/miniclosedai/static/app.js:4390-4556. The SEQUENCE below
// is verified against that file and against app.py; only the Dart API spellings
// are unverified. Do not "simplify" the order of operations to satisfy the
// analyzer — see the createDataChannel note in dial().

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../data/api_client.dart';
import '../data/endpoints.dart';
import '../models/models.dart';
import '../models/stream_frame.dart';

enum CallPhase { idle, connecting, listening, transcribing, thinking, speaking, ended }

/// One line of the live call transcript.
class CallLine {
  CallLine({required this.isUser, required this.text});
  final bool isUser;
  String text;
}

/// A live WebRTC call with a bot.
///
/// ## How the pieces connect
///
/// Signalling is proxied through MiniClosedAI, so the app only ever talks to
/// one origin: configure, offer and events all go to `:8095`.
///
/// **The media does not.** The server is explicit about this
/// (app.py:4931-4935): after the SDP exchange, RTP/UDP audio flows directly
/// between this phone and the voice container on `:8090`. The SDP answer
/// carries the *voice server's* ICE candidates. So a call can complete
/// signalling perfectly and still have no audio if the phone can't reach that
/// host — which is why [failureHint] exists and says so specifically instead of
/// reporting a generic failure.
///
/// Relay mode means the server runs the LLM itself and pushes text to the voice
/// server. Its `turn_request` events are internal plumbing and are filtered out
/// before they reach us (app.py:5230-5236), so there is deliberately no handler
/// for them here.
class CallState extends ChangeNotifier {
  CallState({required this.bot, required ApiClient api, required this.config})
      : _api = api;

  final Bot bot;
  final ApiClient _api;
  final ServerConfig config;

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  RTCDataChannel? _dataChannel;

  SseSession? _session;
  StreamSubscription<Map<String, dynamic>>? _subscription;

  CallPhase phase = CallPhase.idle;
  String? error;

  /// Set when the call failed in the specific way that means "signalling
  /// worked, media didn't" — worth its own message because the fix is a
  /// network one, not something the user can change in the app.
  String? failureHint;

  final List<CallLine> transcript = [];

  bool muted = false;
  bool speakerOn = true;
  bool _connected = false;

  /// True once anything has been persisted server-side, so the chat screen
  /// knows to refetch when the call ends.
  bool didExchangeTurns = false;

  bool _disposed = false;
  Timer? _connectTimeout;

  String get statusText {
    switch (phase) {
      case CallPhase.idle:
        return '';
      case CallPhase.connecting:
        return 'Connecting…';
      case CallPhase.listening:
        return 'Listening';
      case CallPhase.transcribing:
        return 'Transcribing…';
      case CallPhase.thinking:
        return 'Thinking…';
      case CallPhase.speaking:
        return 'Speaking…';
      case CallPhase.ended:
        return 'Call ended';
    }
  }

  // --- dialling -------------------------------------------------------------

  /// Places the call, mirroring the browser's sequence exactly.
  Future<void> dial() async {
    phase = CallPhase.connecting;
    error = null;
    failureHint = null;
    _notify();

    try {
      // 1. The bot's saved voice preferences. The server resolves its own
      //    fallbacks (app.py:4525), so nulls are fine.
      VoiceSettings? voice;
      try {
        voice = (await _api.getBot(bot.id)).voiceSettings;
      } catch (_) {
        // Not worth failing the call over — the server picks defaults.
      }

      // 2. Configure. This body takes `voice` and `language` and NOTHING else:
      //    CallConfigureRequest is extra="forbid" (app.py:4936-4942), and
      //    conv_id / miniclosedai_url are filled in server-side on purpose so a
      //    tampered client can't redirect the voice container.
      await _api.post(
        Endpoints.callConfigure(bot.id),
        body: {
          'voice': voice?.voiceId,
          'language': voice?.language ?? 'en',
        },
      );

      // 3. Microphone.
      _localStream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': false,
      });

      // 4. Peer connection. A blank STUN setting means LAN-only, where host
      //    candidates are all that's needed anyway.
      final iceServers = <Map<String, dynamic>>[
        if (config.stunUrl != null && config.stunUrl!.isNotEmpty)
          {'urls': config.stunUrl},
      ];
      final pc = await createPeerConnection({
        'iceServers': iceServers,
        'sdpSemantics': 'unified-plan',
      });
      _pc = pc;

      pc.onTrack = (RTCTrackEvent event) {
        // Audio-only: flutter_webrtc routes the remote track to the platform
        // audio session, so there is no renderer to attach.
        if (event.streams.isNotEmpty) _applySpeaker();
      };

      pc.onConnectionState = (RTCPeerConnectionState state) {
        _onConnectionState(state);
      };

      // 5. Publish the microphone.
      for (final track in _localStream!.getAudioTracks()) {
        await pc.addTrack(track, _localStream!);
      }

      // 6. The data channel is MANDATORY and must exist before the offer is
      //    created, because FastRTC gates its whole input pump on a
      //    DataChannel being present in the offer SDP. Without it the audio
      //    arrives and the voice-activity detector never fires — the call
      //    connects and the bot simply never hears you. (static/app.js:4470)
      _dataChannel = await pc.createDataChannel(
        'text',
        RTCDataChannelInit(),
      );

      // 7. Offer, then wait for ICE gathering. Non-trickle: the server wants
      //    one complete SDP.
      final offer = await pc.createOffer({});
      await pc.setLocalDescription(offer);
      await _waitForIceGathering(pc);

      final local = await pc.getLocalDescription();
      if (local == null) {
        throw StateError('Local description was never set.');
      }

      // 8. `webrtc_id` is client-generated, used once, and must match between
      //    the offer body and the events URL (static/app.js:4498).
      final webrtcId = _generateWebrtcId();

      final answer = await _api.post(
        Endpoints.callOffer(bot.id),
        body: {
          'sdp': local.sdp,
          'type': local.type,
          'webrtc_id': webrtcId,
        },
      );
      if (answer is! Map) {
        throw StateError('The server did not return an SDP answer.');
      }

      // Validate before handing this to the platform. flutter_webrtc's Android
      // side calls `type.toUpperCase()` with no null check, so a missing field
      // surfaces as "Unable to RTCPeerConnection::setRemoteDescription: Attempt
      // to invoke virtual method ... toUpperCase ... on a null object
      // reference" — which says nothing about the real problem. Fail here with
      // the keys the server actually sent instead.
      final sdp = answer['sdp'];
      final type = answer['type'];
      if (sdp is! String || sdp.isEmpty || type is! String || type.isEmpty) {
        throw StateError(
          'The server did not return a usable SDP answer '
          '(fields: ${answer.keys.join(', ')}). The call session may have '
          'expired — try dialling again.',
        );
      }

      await pc.setRemoteDescription(RTCSessionDescription(sdp, type));

      // 9. Event stream: status, transcript and reply text.
      final session =
          await _api.openSse('GET', Endpoints.callEvents(bot.id, webrtcId));
      _session = session;
      _subscription = session.events.listen(
        _onFrame,
        onError: (Object e) {
          // The events stream dropping is not fatal to the audio path.
          if (kDebugMode) debugPrint('call: events error: $e');
        },
        cancelOnError: false,
      );

      _startConnectTimeout();
      _applySpeaker();
      _notify();
    } catch (e) {
      _fail(describeNetworkError(e));
    }
  }

  /// Waits for candidate gathering, capped so an unreachable STUN server can't
  /// stall the call. The browser uses exactly this 3-second cap
  /// (static/app.js:4544-4556).
  Future<void> _waitForIceGathering(RTCPeerConnection pc) async {
    if (pc.iceGatheringState ==
        RTCIceGatheringState.RTCIceGatheringStateComplete) {
      return;
    }
    final completer = Completer<void>();
    void finish() {
      if (!completer.isCompleted) completer.complete();
    }

    pc.onIceGatheringState = (RTCIceGatheringState state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete) {
        finish();
      }
    };
    Timer(const Duration(milliseconds: 3000), finish);
    await completer.future;
  }

  /// If we never reach `connected`, the problem is almost certainly media
  /// reachability rather than anything the app did wrong.
  void _startConnectTimeout() {
    _connectTimeout?.cancel();
    _connectTimeout = Timer(const Duration(seconds: 15), () {
      if (_disposed || _connected) return;
      failureHint =
          'Connected to MiniClosedAI, but the call could not reach the voice '
          'server\'s media port. Call audio goes directly from this phone to '
          'the voice service, so the phone needs to be on the same network as '
          'it.';
      _notify();
    });
  }

  void _onConnectionState(RTCPeerConnectionState state) {
    if (_disposed) return;
    switch (state) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        _connected = true;
        _connectTimeout?.cancel();
        failureHint = null;
        // Only claim "Listening" once media is actually up — saying it during
        // the handshake teaches the user to talk into a dead line.
        if (phase == CallPhase.connecting) phase = CallPhase.listening;
        _applySpeaker();
        break;
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        if (phase != CallPhase.ended) {
          _fail(failureHint ?? 'The call was disconnected.');
        }
        break;
      default:
        break;
    }
    _notify();
  }

  // --- events ---------------------------------------------------------------

  void _onFrame(Map<String, dynamic> json) {
    if (_disposed) return;
    final frame = StreamFrame.parse(json);

    switch (frame.kind) {
      case FrameKind.status:
        phase = _phaseFor(frame.text) ?? phase;
        break;

      case FrameKind.transcript:
        // A new user utterance closes off whatever the bot was saying.
        final text = frame.text ?? '';
        if (text.isNotEmpty) {
          transcript.add(CallLine(isUser: true, text: text));
          didExchangeTurns = true;
        }
        phase = CallPhase.thinking;
        break;

      case FrameKind.chunk:
        final text = frame.text ?? '';
        if (text.isEmpty) break;
        if (transcript.isEmpty || transcript.last.isUser) {
          transcript.add(CallLine(isUser: false, text: text));
        } else {
          transcript.last.text += text;
        }
        didExchangeTurns = true;
        break;

      case FrameKind.error:
        // Explicitly NOT a hang-up. The browser logs these and keeps the call
        // running (static/app.js:4336-4340) because they're usually a single
        // sentence failing to synthesise.
        if (kDebugMode) debugPrint('call: ${frame.text}');
        break;

      case FrameKind.end:
        phase = CallPhase.listening;
        break;

      case FrameKind.audio:
      case FrameKind.thinking:
      case FrameKind.thinkingTruncated:
      case FrameKind.unknown:
        // Audio never arrives here — it's carried by the media stream, not the
        // event stream.
        break;
    }
    _notify();
  }

  static CallPhase? _phaseFor(String? status) {
    switch (status) {
      case 'connecting':
        return CallPhase.connecting;
      case 'listening':
        return CallPhase.listening;
      case 'transcribing':
        return CallPhase.transcribing;
      case 'thinking':
      case 'searching_knowledge':
        return CallPhase.thinking;
      case 'speaking':
        return CallPhase.speaking;
      default:
        return null;
    }
  }

  // --- controls -------------------------------------------------------------

  void toggleMute() {
    muted = !muted;
    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getAudioTracks()) {
        track.enabled = !muted;
      }
    }
    _notify();
  }

  void toggleSpeaker() {
    speakerOn = !speakerOn;
    _applySpeaker();
    _notify();
  }

  void _applySpeaker() {
    try {
      // Without this, an audio-only call comes out of the earpiece, which for
      // a bot conversation is almost never what someone wants.
      Helper.setSpeakerphoneOn(speakerOn);
    } catch (e) {
      if (kDebugMode) debugPrint('call: speaker toggle failed: $e');
    }
  }

  Future<void> hangUp() async {
    if (phase == CallPhase.ended) return;
    phase = CallPhase.ended;
    _notify();
    await _teardown();
  }

  void _fail(String message) {
    if (_disposed) return;
    error = message;
    phase = CallPhase.ended;
    _notify();
    unawaited(_teardown());
  }

  Future<void> _teardown() async {
    _connectTimeout?.cancel();
    _connectTimeout = null;

    final subscription = _subscription;
    final session = _session;
    _subscription = null;
    _session = null;
    await subscription?.cancel();
    await session?.close();

    try {
      await _dataChannel?.close();
    } catch (_) {
      // Already closed with the peer connection.
    }
    _dataChannel = null;

    final stream = _localStream;
    _localStream = null;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        try {
          await track.stop();
        } catch (_) {
          // Best effort.
        }
      }
      try {
        await stream.dispose();
      } catch (_) {
        // Best effort.
      }
    }

    final pc = _pc;
    _pc = null;
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {
        // Best effort.
      }
      try {
        await pc.dispose();
      } catch (_) {
        // Best effort.
      }
    }
  }

  /// RFC 4122 v4, matching what the browser gets from `crypto.randomUUID()`.
  static String _generateWebrtcId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 1
    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_teardown());
    super.dispose();
  }
}

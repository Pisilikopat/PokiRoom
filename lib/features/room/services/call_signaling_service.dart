// lib/features/room/services/call_signaling_service.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'voice_recorder_service.dart';

/// WebRTC + Supabase Realtime ile sesli arama sinyalizasyonu.
/// P2P WebRTC, STUN + TURN ile NAT/CGNAT aşımı, güvenli lifecycle ve yarış korumalı akış.
class CallSignalingService extends ChangeNotifier {
  CallSignalingService({
    required this.roomId,
    required this.myId,
    required this.partnerId,
    SupabaseClient? client,
  }) : _db = client ?? Supabase.instance.client;

  final String roomId;
  final String myId;
  final String partnerId;
  final SupabaseClient _db;

  // ───────────── Durum ─────────────
  CallState _state = CallState.idle;
  CallState get state => _state;

  bool _isCaller = false;
  bool get isCaller => _isCaller;

  Duration _callDuration = Duration.zero;
  Duration get callDuration => _callDuration;

  bool _isMuted = false;
  bool get isMuted => _isMuted;

  bool _isSpeakerOn = false;
  bool get isSpeakerOn => _isSpeakerOn;

  // ───────────── Dahili ─────────────
  RealtimeChannel? _channel;
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  MediaStream? _fallbackRemoteStream;
  Timer? _durationTimer;
  Timer? _ringingTimer;
  Timer? _connectingTimeoutTimer;
  Timer? _disconnectGraceTimer;
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  RTCVideoRenderer get remoteRenderer => _remoteRenderer;

  bool _disposed = false;
  bool _endingCall = false;
  int _callGen = 0;

  // ICE Candidates & Offer Buffer (Yarış durumlarını önlemek için)
  final List<RTCIceCandidate> _pendingCandidates = [];
  bool _hasRemoteDescription = false;
  Map<String, String>? _pendingOffer;

  static const Map<String, dynamic> _iceServers = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun2.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
      {'urls': 'stun:openrelay.metered.ca:80'},
      {
        'urls': 'turn:openrelay.metered.ca:80',
        'username': 'openrelayproject',
        'credential': 'openrelayproject',
      },
      {
        'urls': 'turn:openrelay.metered.ca:443',
        'username': 'openrelayproject',
        'credential': 'openrelayproject',
      },
      {
        'urls': 'turn:openrelay.metered.ca:443?transport=tcp',
        'username': 'openrelayproject',
        'credential': 'openrelayproject',
      },
      {
        'urls': 'turn:relay.metered.ca:80',
        'username': 'openrelayproject',
        'credential': 'openrelayproject',
      },
      {
        'urls': 'turn:relay.metered.ca:443',
        'username': 'openrelayproject',
        'credential': 'openrelayproject',
      },
      {
        'urls': 'turn:relay.metered.ca:443?transport=tcp',
        'username': 'openrelayproject',
        'credential': 'openrelayproject',
      },
    ],
    'sdpSemantics': 'unified-plan',
    'iceCandidatePoolSize': 2,
  };

  // ───────────── Stream controllers ─────────────
  final _onIncomingCall = StreamController<IncomingCallEvent>.broadcast();
  final _onCallEnded = StreamController<CallEndReason>.broadcast();
  final _onRemoteStream = StreamController<MediaStream>.broadcast();

  Stream<IncomingCallEvent> get onIncomingCall => _onIncomingCall.stream;
  Stream<CallEndReason> get onCallEnded => _onCallEnded.stream;
  Stream<MediaStream> get onRemoteStream => _onRemoteStream.stream;

  void _notifySafe() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // ───────────── Başlatma ─────────────

  Future<void> init() async {
    if (_disposed) return;
    try {
      await _remoteRenderer.initialize();
    } catch (_) {}
    if (_disposed) return;

    final ch = _db.channel('room:$roomId:call');
    _channel = ch;
    ch
        .onBroadcast(event: 'call_invite', callback: _onCallInvite)
        .onBroadcast(event: 'call_accept', callback: _onCallAccept)
        .onBroadcast(event: 'call_reject', callback: _onCallReject)
        .onBroadcast(event: 'call_offer', callback: _onCallOffer)
        .onBroadcast(event: 'call_answer', callback: _onCallAnswer)
        .onBroadcast(event: 'ice_candidate', callback: _onIceCandidate)
        .onBroadcast(event: 'call_end', callback: _onCallEnd)
        .subscribe((status, [error]) {
      if (status == RealtimeSubscribeStatus.channelError) {
        debugPrint('[CallSignaling] channel error: $error');
      }
    });
  }

  // ───────────── Arama başlat ─────────────

  Future<void> startCall() async {
    if (_disposed || _state != CallState.idle) return;
    VoiceRecorderService.pauseAnyPlayback();
    _callGen++;
    _isCaller = true;
    _setState(CallState.calling);

    await _broadcast('call_invite', {'from': myId});
    if (_disposed || _state != CallState.calling) return;

    _ringingTimer?.cancel();
    _ringingTimer = Timer(const Duration(seconds: 30), () {
      if (!_disposed && _state == CallState.calling) {
        unawaited(_endCall(CallEndReason.noAnswer, local: true));
      }
    });
  }

  // ───────────── Aramayı kabul et ─────────────

  Future<void> acceptCall() async {
    if (_disposed || _state != CallState.ringing) return;
    VoiceRecorderService.pauseAnyPlayback();
    final gen = ++_callGen;
    _ringingTimer?.cancel();
    _setState(CallState.connecting);
    _startConnectingTimeout();

    try {
      await _setupPeerConnection(isOffer: false, generation: gen);
      if (_disposed || gen != _callGen || _state == CallState.idle) return;

      await _broadcast('call_accept', {'from': myId});
      if (_disposed || gen != _callGen || _state == CallState.idle) return;

      if (_pendingOffer != null) {
        final offer = _pendingOffer!;
        _pendingOffer = null;
        await _processOffer(offer['sdp']!, 'offer');
      }
    } catch (e) {
      debugPrint('[CallSignaling] acceptCall error: $e');
      await _endCall(CallEndReason.connectionLost, local: true);
    }
  }

  // ───────────── Aramayı reddet ─────────────

  Future<void> rejectCall() async {
    if (_disposed) return;
    _callGen++;
    _ringingTimer?.cancel();
    _connectingTimeoutTimer?.cancel();
    _disconnectGraceTimer?.cancel();
    await _broadcast('call_reject', {'from': myId});
    _setState(CallState.idle);
  }

  // ───────────── Aramayı bitir ─────────────

  Future<void> endCall() async {
    await _endCall(CallEndReason.ended, local: true);
  }

  // ───────────── Mikrofon & Hoparlör ─────────────

  void toggleMute() {
    if (_disposed) return;
    _isMuted = !_isMuted;
    _localStream?.getAudioTracks().forEach((t) {
      t.enabled = !_isMuted;
    });
    _notifySafe();
  }

  Future<void> toggleSpeaker() async {
    if (_disposed || kIsWeb) return;
    _isSpeakerOn = !_isSpeakerOn;
    try {
      await Helper.setSpeakerphoneOn(_isSpeakerOn);
    } catch (_) {}
    _notifySafe();
  }

  // ───────────── Broadcast yardımcıları ─────────────

  Future<void> _broadcast(String event, Map<String, dynamic> payload) async {
    final ch = _channel;
    if (_disposed || ch == null) return;
    try {
      await ch
          .sendBroadcastMessage(event: event, payload: payload)
          .timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('[CallSignaling] broadcast $event skipped: $e');
    }
  }

  // ───────────── Olay işleyicileri ─────────────

  void _onCallInvite(Map<String, dynamic> payload) {
    if (_disposed) return;
    final from = _extract(payload, 'from') as String?;
    if (from == myId) return;

    // İki taraf aynı anda ararsa ID sıralamasına göre glare kilidini çöz
    if (_state == CallState.calling &&
        from != null &&
        myId.compareTo(from) > 0) {
      _ringingTimer?.cancel();
      _isCaller = false;
      _state = CallState.idle;
    }

    if (_state != CallState.idle) return;
    _ringingTimer?.cancel();
    _ringingTimer = Timer(const Duration(seconds: 30), () {
      if (!_disposed && _state == CallState.ringing) {
        unawaited(_endCall(CallEndReason.noAnswer, local: false));
      }
    });
    _setState(CallState.ringing);
    if (!_onIncomingCall.isClosed) {
      _onIncomingCall.add(IncomingCallEvent(callerId: from ?? partnerId));
    }
  }

  Future<void> _onCallAccept(Map<String, dynamic> payload) async {
    if (_disposed) return;
    final from = _extract(payload, 'from') as String?;
    if (from == myId || _state != CallState.calling) return;
    final gen = ++_callGen;
    _ringingTimer?.cancel();
    _setState(CallState.connecting);
    _startConnectingTimeout();
    try {
      await _setupPeerConnection(isOffer: true, generation: gen);
    } catch (e) {
      debugPrint('[CallSignaling] onCallAccept setup error: $e');
      await _endCall(CallEndReason.connectionLost, local: true);
    }
  }

  void _onCallReject(Map<String, dynamic> payload) {
    if (_disposed) return;
    final from = _extract(payload, 'from') as String?;
    if (from == myId) return;
    unawaited(_endCall(CallEndReason.rejected, local: false));
  }

  Future<void> _onCallOffer(Map<String, dynamic> payload) async {
    if (_disposed) return;
    final from = _extract(payload, 'from') as String?;
    if (from == myId) return;
    final sdp = _extract(payload, 'sdp') as String?;
    if (sdp == null || sdp.isEmpty) return;

    const sdpType = 'offer';

    if (_pc == null) {
      // PeerConnection + mikrofon hazır olana kadar offer'ı beklet
      _pendingOffer = {'sdp': sdp, 'type': sdpType};
      return;
    }

    await _processOffer(sdp, sdpType);
  }

  Future<void> _processOffer(String sdp, String type) async {
    final pc = _pc;
    if (_disposed || pc == null) return;
    try {
      final validSdpType =
          (type == 'offer' || type == 'answer') ? type : 'offer';
      await pc.setRemoteDescription(RTCSessionDescription(sdp, validSdpType));
      await _drainPendingCandidates();
      if (_disposed || _pc != pc) return;

      final answer = await pc.createAnswer({
        'offerToReceiveAudio': 1,
        'offerToReceiveVideo': 0,
      });
      await pc.setLocalDescription(answer);
      if (_disposed || _pc != pc) return;

      await _broadcast('call_answer', {
        'from': myId,
        'sdp': answer.sdp,
        'sdpType': 'answer',
        'type': 'answer',
      });
    } catch (e) {
      debugPrint('[CallSignaling] processOffer error: $e');
    }
  }

  Future<void> _onCallAnswer(Map<String, dynamic> payload) async {
    if (_disposed) return;
    final from = _extract(payload, 'from') as String?;
    if (from == myId) return;
    final sdp = _extract(payload, 'sdp') as String?;
    final pc = _pc;
    if (sdp == null || sdp.isEmpty || pc == null) return;

    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
      await _drainPendingCandidates();
    } catch (e) {
      debugPrint('[CallSignaling] onCallAnswer error: $e');
    }
  }

  Future<void> _onIceCandidate(Map<String, dynamic> payload) async {
    if (_disposed) return;
    final from = _extract(payload, 'from') as String?;
    if (from == myId) return;
    final candidateStr = _extract(payload, 'candidate') as String?;
    final rawSdpMid = _extract(payload, 'sdpMid') as String?;
    final rawIndex = _extract(payload, 'sdpMLineIndex');
    final sdpMLineIndex = (rawIndex is num) ? rawIndex.toInt() : 0;
    final sdpMid = rawSdpMid ?? sdpMLineIndex.toString();

    if (candidateStr == null || candidateStr.isEmpty) return;

    final candidate = RTCIceCandidate(candidateStr, sdpMid, sdpMLineIndex);

    final pc = _pc;
    if (pc != null && _hasRemoteDescription) {
      try {
        await pc.addCandidate(candidate);
      } catch (e) {
        debugPrint('[CallSignaling] addCandidate error: $e');
      }
    } else {
      _pendingCandidates.add(candidate);
    }
  }

  Future<void> _drainPendingCandidates() async {
    _hasRemoteDescription = true;
    final pc = _pc;
    if (pc == null || _pendingCandidates.isEmpty) return;
    final queued = List<RTCIceCandidate>.from(_pendingCandidates);
    _pendingCandidates.clear();
    for (final candidate in queued) {
      if (_disposed || _pc != pc) break;
      try {
        await pc.addCandidate(candidate);
      } catch (e) {
        debugPrint('[CallSignaling] drainCandidate error: $e');
      }
    }
  }

  void _onCallEnd(Map<String, dynamic> payload) {
    if (_disposed) return;
    final from = _extract(payload, 'from') as String?;
    if (from == myId) return;
    unawaited(_endCall(CallEndReason.ended, local: false));
  }

  // ───────────── WebRTC peer bağlantısı ─────────────

  Future<void> _setupPeerConnection({
    required bool isOffer,
    required int generation,
  }) async {
    _hasRemoteDescription = false;
    _pendingCandidates.clear();
    if (isOffer) _pendingOffer = null;

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await Permission.bluetoothConnect.request();
      } catch (_) {}
    }

    final pc = await createPeerConnection(_iceServers);
    MediaStream? stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
          'channelCount': 1,
        },
        'video': false,
      });

      if (_disposed || generation != _callGen) {
        await _disposeMediaStream(stream);
        await _disposePeerConnection(pc);
        return;
      }

      for (final track in stream.getAudioTracks()) {
        track.enabled = !_isMuted;
        await pc.addTrack(track, stream);
      }

      if (_disposed || generation != _callGen) {
        await _disposeMediaStream(stream);
        await _disposePeerConnection(pc);
        return;
      }

      _localStream = stream;
      _pc = pc;
    } catch (e) {
      await _disposeMediaStream(stream);
      await _disposePeerConnection(pc);
      rethrow;
    }

    if (!kIsWeb) {
      try {
        await Helper.setSpeakerphoneOn(_isSpeakerOn);
      } catch (_) {}
    }

    pc.onIceCandidate = (candidate) {
      if (_disposed || _pc != pc) return;
      if (candidate.candidate != null && candidate.candidate!.isNotEmpty) {
        _broadcast('ice_candidate', {
          'from': myId,
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid ?? (candidate.sdpMLineIndex?.toString() ?? '0'),
          'sdpMLineIndex': candidate.sdpMLineIndex ?? 0,
        });
      }
    };

    pc.onTrack = (event) {
      if (_disposed || _pc != pc) return;
      debugPrint('[CallSignaling] onTrack: streams=${event.streams.length}');
      if (event.streams.isNotEmpty) {
        final remoteStream = event.streams.first;
        _remoteRenderer.srcObject = remoteStream;
        try {
          _remoteRenderer.muted = false;
        } catch (_) {}
        if (!_onRemoteStream.isClosed) {
          _onRemoteStream.add(remoteStream);
        }
      } else {
        unawaited(
          createLocalMediaStream('remote_audio').then((remoteStream) async {
            if (_disposed || _pc != pc) {
              await remoteStream.dispose();
              return;
            }
            _fallbackRemoteStream = remoteStream;
            await remoteStream.addTrack(event.track);
            _remoteRenderer.srcObject = remoteStream;
            if (!_onRemoteStream.isClosed) {
              _onRemoteStream.add(remoteStream);
            }
          }).catchError((_) {}),
        );
      }
    };

    pc.onConnectionState = (connState) {
      if (_disposed || _pc != pc) return;
      debugPrint('[CallSignaling] onConnectionState: $connState');
      if (connState == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _disconnectGraceTimer?.cancel();
        _markConnected();
      } else if (connState ==
          RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        _scheduleDisconnectGrace(pc);
      } else if (connState ==
          RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        unawaited(_endCall(CallEndReason.connectionLost, local: false));
      }
    };

    pc.onIceConnectionState = (iceState) {
      if (_disposed || _pc != pc) return;
      debugPrint('[CallSignaling] onIceConnectionState: $iceState');
      if (iceState == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          iceState == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        _disconnectGraceTimer?.cancel();
        _markConnected();
      } else if (iceState ==
          RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        _scheduleDisconnectGrace(pc);
      } else if (iceState ==
          RTCIceConnectionState.RTCIceConnectionStateFailed) {
        unawaited(_endCall(CallEndReason.connectionLost, local: false));
      }
    };

    if (isOffer) {
      final offer = await pc.createOffer({
        'offerToReceiveAudio': 1,
        'offerToReceiveVideo': 0,
      });
      await pc.setLocalDescription(offer);
      if (_disposed || generation != _callGen) return;
      await _broadcast('call_offer', {
        'from': myId,
        'sdp': offer.sdp,
        'sdpType': 'offer',
        'type': 'offer',
      });
    }
  }

  void _scheduleDisconnectGrace(RTCPeerConnection pc) {
    if (_disconnectGraceTimer?.isActive ?? false) return;
    try {
      pc.restartIce();
    } catch (_) {}
    _disconnectGraceTimer = Timer(const Duration(seconds: 4), () {
      if (!_disposed && _pc == pc && _state != CallState.idle) {
        unawaited(_endCall(CallEndReason.connectionLost, local: false));
      }
    });
  }

  void _markConnected() {
    _connectingTimeoutTimer?.cancel();
    if (_disposed) return;
    if (_state != CallState.active) {
      _setState(CallState.active);
      _startDurationTimer();
    }
  }

  void _startConnectingTimeout() {
    _connectingTimeoutTimer?.cancel();
    _connectingTimeoutTimer = Timer(const Duration(seconds: 30), () {
      if (!_disposed && _state == CallState.connecting) {
        debugPrint('[CallSignaling] Connection timed out after 30s');
        unawaited(_endCall(CallEndReason.connectionLost, local: true));
      }
    });
  }

  void _startDurationTimer() {
    _durationTimer?.cancel();
    _callDuration = Duration.zero;
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      _callDuration += const Duration(seconds: 1);
      _notifySafe();
    });
  }

  void _setState(CallState s) {
    if (_disposed || _state == s) return;
    _state = s;
    _notifySafe();
  }

  Future<void> _disposeMediaStream(MediaStream? stream) async {
    if (stream == null) return;
    for (final t in stream.getTracks()) {
      try {
        await t.stop();
      } catch (_) {}
    }
    try {
      await stream.dispose();
    } catch (_) {}
  }

  Future<void> _disposePeerConnection(RTCPeerConnection? pc) async {
    if (pc == null) return;
    try {
      await pc.close();
    } catch (_) {}
    try {
      await pc.dispose();
    } catch (_) {}
  }

  Future<void> _endCall(CallEndReason reason, {required bool local}) async {
    if (_endingCall || _state == CallState.idle) return;
    _endingCall = true;
    _callGen++;

    _ringingTimer?.cancel();
    _connectingTimeoutTimer?.cancel();
    _durationTimer?.cancel();
    _disconnectGraceTimer?.cancel();

    try {
      if (local && !_disposed) {
        await _broadcast('call_end', {'from': myId});
      }

      _pendingCandidates.clear();
      _pendingOffer = null;
      _hasRemoteDescription = false;

      final localStream = _localStream;
      _localStream = null;
      await _disposeMediaStream(localStream);

      final fallbackRemote = _fallbackRemoteStream;
      _fallbackRemoteStream = null;
      await _disposeMediaStream(fallbackRemote);

      if (!_disposed) {
        try {
          _remoteRenderer.srcObject = null;
        } catch (_) {}
      }

      final pc = _pc;
      _pc = null;
      await _disposePeerConnection(pc);

      if (!kIsWeb && _isSpeakerOn) {
        try {
          await Helper.setSpeakerphoneOn(false);
        } catch (_) {}
      }
    } finally {
      _isMuted = false;
      _isSpeakerOn = false;
      _callDuration = Duration.zero;
      _isCaller = false;
      _endingCall = false;

      if (!_disposed) {
        _setState(CallState.idle);
        if (!_onCallEnded.isClosed) {
          _onCallEnded.add(reason);
        }
      }
    }
  }

  dynamic _extract(Map<String, dynamic> payload, String key) {
    final nested = payload['payload'];
    if (nested is Map) {
      final val = nested[key];
      if (val != null) return val;
    }
    if (key == 'type' && payload['type'] == 'broadcast') {
      return null;
    }
    return payload[key];
  }

  @override
  void dispose() {
    _disposed = true;
    _endingCall = true;
    _callGen++;
    _ringingTimer?.cancel();
    _connectingTimeoutTimer?.cancel();
    _durationTimer?.cancel();
    _disconnectGraceTimer?.cancel();
    _pendingCandidates.clear();
    _pendingOffer = null;

    final localStream = _localStream;
    _localStream = null;
    final fallbackRemote = _fallbackRemoteStream;
    _fallbackRemoteStream = null;
    final pc = _pc;
    _pc = null;
    final ch = _channel;
    _channel = null;

    unawaited(_disposeMediaStream(localStream));
    unawaited(_disposeMediaStream(fallbackRemote));
    unawaited(_disposePeerConnection(pc));
    if (ch != null) {
      unawaited(_db.removeChannel(ch));
    }

    try {
      _remoteRenderer.srcObject = null;
      _remoteRenderer.dispose();
    } catch (_) {}

    _onIncomingCall.close();
    _onCallEnded.close();
    _onRemoteStream.close();
    super.dispose();
  }
}

enum CallState { idle, calling, ringing, connecting, active }

enum CallEndReason { ended, rejected, noAnswer, connectionLost }

class IncomingCallEvent {
  const IncomingCallEvent({required this.callerId});
  final String callerId;
}

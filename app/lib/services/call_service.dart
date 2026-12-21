import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'realtime.dart';
import 'sounds.dart';
import 'wallet.dart';

enum CallPhase {
  idle,
  searching,
  // Calling a friend directly, waiting for them to answer.
  ringing,
  connecting,
  inCall,
  ended,
  noMatch,
  error,
}

/// Someone calling me directly (a friend, or from People), not yet answered.
class IncomingRing {
  const IncomingRing(
    this.id,
    this.from, {
    this.rate = 0,
    this.friend = true,
    this.video = false,
  });
  final String id;
  final Peer from;

  /// A video call.
  final bool video;

  /// What they pay me per minute (0 = free).
  final int rate;
  final bool friend;
}

class Peer {
  Peer(this.id, this.name, this.gender, [this.avatarUrl, this.rate = 0])
    : videoCalls = false,
      videoRate = 0;

  Peer.full(
    this.id,
    this.name,
    this.gender,
    this.avatarUrl, {
    this.rate = 0,
    this.videoCalls = false,
    this.videoRate = 0,
  });

  final String id, name, gender;
  final String? avatarUrl;

  /// What calling them costs per minute, in paise (0 = free).
  final int rate;

  /// They take video calls, at videoRate per minute (paise, 0 = free).
  final bool videoCalls;
  final int videoRate;

  factory Peer.fromJson(Map<String, dynamic> p) => Peer.full(
    p['id'],
    p['display_name'] ?? '',
    p['gender'] ?? '',
    p['avatar_url'],
    rate: (p['rate_per_minute'] as num?)?.toInt() ?? 0,
    videoCalls: p['video_calls'] == true,
    videoRate: (p['video_rate_per_minute'] as num?)?.toInt() ?? 0,
  );
}

/// Find someone found a person ready to receive calls who charges: the
/// searcher says whether to call them.
class MatchOffer {
  const MatchOffer(this.id, this.peer, this.rate);
  final String id;
  final Peer peer;

  /// What calling them costs per minute (paise).
  final int rate;
}

class MatchPrefs {
  MatchPrefs({
    required this.want,
    required this.languages,
    required this.maxDistanceKm,
  });
  final String want; // male | female | any
  final List<String> languages;
  final double maxDistanceKm; // 0 = anywhere

  Map<String, dynamic> toJson() => {
    'type': 'match.request',
    'want': want,
    'languages': languages,
    'max_distance_km': maxDistanceKm,
  };
}

/// Drives one call at a time: search -> WebRTC connect -> talk -> summary.
/// The server owns the clock; this class only reports "audio connected".
/// An emoji sent during a call, by me or by the other person.
class Reaction {
  const Reaction(this.emoji, {required this.mine, this.gift, this.net = 0});
  final String emoji;
  final bool mine;

  /// Set for a paid gift; net is what the receiver gets after the cut.
  final GiftItem? gift;
  final int net;
}

/// Emojis that can be sent during a call (the server relays only these).
const reactionEmojis = ['❤️', '😘', '😍', '😂', '🌹', '👏', '🔥', '😮'];

class CallService extends ChangeNotifier {
  CallService(this._rt) {
    _sub = _rt.messages.listen(_onMessage);
  }

  final Realtime _rt;
  late final StreamSubscription _sub;

  CallPhase phase = CallPhase.idle;
  String? errorCode;
  String? callId;
  Peer? peer;
  List<String> commonLanguages = [];

  /// Every language the other person speaks (shown behind their photo).
  List<String> peerLanguages = [];
  DateTime? startedAt;
  int maxSeconds = 0;

  /// Paid call: the rate per minute, and whether I pay it (else I earn it).
  int rate = 0;
  bool iPay = false;

  /// Minutes charged so far; for the payer, their balance and when the
  /// paid time runs out (the call is cut then unless the next minute is paid).
  int paidMinutes = 0;
  int balance = 0;
  DateTime? paidUntil;
  int earned = 0;

  /// Minutes left when the payer was last warned their money runs out
  /// (they are warned again at each lower minute); 0 = not yet.
  int lowBalanceWarnedAt = 0;

  /// Seconds of talk left on my money (payer of a paid call), or null.
  /// [wallet] is my current balance from WalletService, which also sees
  /// deposits made during the call; [balance] here only changes with each
  /// minute's charge.
  int? secondsLeft([int? wallet]) {
    if (!iPay || rate == 0 || paidUntil == null) return null;
    final extra = (wallet ?? balance) ~/ rate * 60;
    return paidUntil!.difference(DateTime.now()).inSeconds + extra;
  }

  String? lastReason;
  int lastTalkMinutes = 0, lastTalkSpent = 0, lastTalkEarned = 0;
  int lastDuration = 0;
  bool endedByMe = false;
  bool muted = false;
  bool speaker = false;

  MatchPrefs? _prefs;
  MatchPrefs? get lastPrefs => _prefs;

  final _reactions = StreamController<Reaction>.broadcast();
  final _giftErrors = StreamController<String>.broadcast();
  final _giftDismissed = StreamController<void>.broadcast();

  /// The pinned gift was removed by its receiver (us or the other person).
  Stream<void> get giftDismissed => _giftDismissed.stream;

  /// Receiver removes the pinned gift; it goes from both screens.
  void dismissGift() {
    if (callId == null) return;
    _rt.send({'type': 'gift.dismiss', 'call_id': callId});
    _giftDismissed.add(null);
  }

  Stream<String> get giftErrors => _giftErrors.stream;

  final _videoDeclined = StreamController<void>.broadcast();

  /// The other person said no to switching to video.
  Stream<void> get videoDeclined => _videoDeclined.stream;

  /// A direct call (friend or profile): it can be switched to video.
  bool get canSwitchToVideo =>
      _friendCall && !video && phase == CallPhase.inCall;

  /// I asked to switch to video and wait for the other person.
  bool videoAsking = false;

  /// The other person asks to switch to video: the rate from then on (paise
  /// per minute; 0 = free) and whether I'd pay it. Null when nobody asks.
  ({int rate, bool iPay})? videoAsked;

  /// Asks the other person to turn this voice call into video.
  void requestVideo() {
    if (!canSwitchToVideo || videoAsking) return;
    videoAsking = true;
    notifyListeners();
    _rt.send({'type': 'call.video_request', 'call_id': callId});
  }

  /// Answers the other person's request to switch to video.
  void answerVideo(bool accept) {
    if (videoAsked == null) return;
    videoAsked = null;
    notifyListeners();
    _rt.send({
      'type': 'call.video_answer',
      'call_id': callId,
      'accept': accept,
    });
  }

  // The callee holds the other side's new offer until its camera is added,
  // so its answer sends video too.
  bool _videoPending = false;

  /// Both agreed: add my camera to the running call and renegotiate (the
  /// caller makes the new offer).
  Future<void> _turnOnVideo(int newRate) async {
    video = true;
    videoAsking = false;
    videoAsked = null;
    if (rate > 0) rate = newRate;
    speaker = true;
    // Set before any await: the other side's offer may arrive meanwhile.
    _videoPending = !_isCaller;
    if (!kIsWeb) await Helper.setSpeakerphoneOn(true);
    notifyListeners();
    final pc = _pc, mic = _mic;
    if (pc == null || mic == null) return;
    try {
      final cam = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {
          'facingMode': 'user',
          'width': {'ideal': 640},
          'height': {'ideal': 480},
          'frameRate': {'ideal': 24},
        },
      });
      for (final t in cam.getVideoTracks()) {
        await mic.addTrack(t);
        await pc.addTrack(t, mic);
      }
      localVideo = RTCVideoRenderer();
      await localVideo!.initialize();
      localVideo!.srcObject = mic;
    } catch (e) {
      // No camera (or no permission): we still see theirs.
      debugPrint('camera for video switch: $e');
    }
    if (_isCaller) {
      final offer = await pc.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': true,
      });
      await pc.setLocalDescription(offer);
      _signal({'sdp': offer.sdp, 'type': offer.type});
    } else {
      _videoPending = false;
      final held = List.of(_earlySignals);
      _earlySignals.clear();
      for (final d in held) {
        await _onSignal(d);
      }
    }
    notifyListeners();
  }

  DateTime _lastGift = DateTime(0);

  // Gift totals of the last call (from call.ended), for the summary screen.
  int lastGiftsEarned = 0, lastGiftsReceived = 0;
  int lastGiftsSpent = 0, lastGiftsSent = 0;

  /// Sends a paid gift; the server charges the wallet and confirms with
  /// gift.sent (or gift.error).
  void sendGift(String giftId) {
    if (phase != CallPhase.inCall || callId == null) return;
    final now = DateTime.now();
    if (now.difference(_lastGift) < const Duration(milliseconds: 600)) return;
    _lastGift = now;
    _rt.send({'type': 'gift.send', 'call_id': callId, 'gift_id': giftId});
  }

  Reaction _giftReaction(Map<String, dynamic> m, {required bool mine}) {
    final g = Map<String, dynamic>.from(m['gift']);
    final item = GiftItem(
      g['gift_id'],
      g['emoji'],
      (g['price'] as num).toInt(),
    );
    return Reaction(
      item.emoji,
      mine: mine,
      gift: item,
      net: (g['net'] as num?)?.toInt() ?? 0,
    );
  }

  Stream<Reaction> get reactions => _reactions.stream;
  DateTime _lastReact = DateTime(0);

  /// Sends an emoji to the other person and shows it here too.
  void react(String emoji) {
    if (phase != CallPhase.inCall || callId == null) return;
    final now = DateTime.now();
    if (now.difference(_lastReact) < const Duration(milliseconds: 200)) return;
    _lastReact = now;
    _rt.send({'type': 'call.react', 'call_id': callId, 'emoji': emoji});
    _reactions.add(Reaction(emoji, mine: true));
  }

  RTCPeerConnection? _pc;
  MediaStream? _mic; // my microphone, and camera on a video call
  // Plays the other person's audio (and shows their video on a video call).
  // Browsers only play remote WebRTC audio through a media element; on web
  // the renderer creates a hidden <audio autoplay>.
  RTCVideoRenderer? _remoteAudio;
  MediaStream? _remoteStream;

  /// A video call: set when it starts ringing or is accepted.
  bool video = false;
  bool cameraOn = true;
  bool frontCamera = true;

  /// My camera preview, and the other person's video (video calls).
  RTCVideoRenderer? localVideo;
  RTCVideoRenderer? get remoteVideo => _remoteAudio;

  /// The other person's video has arrived.
  bool remoteVideoReady = false;
  bool _isCaller = false;
  bool _reportedConnected = false;
  final _pendingCandidates = <RTCIceCandidate>[];
  bool _remoteSet = false;
  // Signals that arrive while we're still asking for the mic / building the
  // peer connection. Answering an offer before the mic track is added would
  // produce a receive-only answer: the other person would never hear us.
  bool _ready = false;
  final _earlySignals = <Map<String, dynamic>>[];

  // Media health, shown on the call screen and reported to the server log.
  Timer? _diagTimer;
  int _diagTicks = 0;
  String iceState = '';
  int bytesIn = 0, bytesOut = 0;
  int _lastBytesIn = 0;
  bool audioFlowing =
      false; // bytes from the other person arrived in the last few seconds
  String route = ''; // host | srflx | relay
  String? mediaError;

  bool get busy =>
      phase == CallPhase.searching ||
      phase == CallPhase.ringing ||
      phase == CallPhase.connecting ||
      phase == CallPhase.inCall;

  /// Starts a search. Ignored while already searching or in a call, so a
  /// double tap can't send two requests (the second would come back as
  /// "already_in_call" and break the call screen).
  void findMatch(MatchPrefs prefs) {
    if (busy) return;
    _startSearch(prefs);
  }

  void _startSearch(MatchPrefs prefs) {
    _prefs = prefs;
    _reset();
    _friendCall = false;
    searchStartedAt = DateTime.now();
    phase = CallPhase.searching;
    notifyListeners();
    _rt.send(prefs.toJson());
  }

  /// When this search began (it keeps counting while someone it found is
  /// rung or offered, and after they say no).
  DateTime? searchStartedAt;

  /// Someone ready to receive calls, who charges, found by the search:
  /// call them or skip. Free ones are rung without asking.
  MatchOffer? offer;

  // The ring under way was started by the search, not by me: if it doesn't
  // become a call, the search goes on.
  bool _searchRing = false;

  /// The ring under way is someone the search found.
  bool get foundBySearch => _searchRing;

  void acceptOffer() {
    final o = offer;
    if (o == null) return;
    offer = null;
    _rt.send({'type': 'match.offer_accept', 'offer_id': o.id});
    notifyListeners();
  }

  void skipOffer() {
    final o = offer;
    if (o == null) return;
    offer = null;
    _rt.send({'type': 'match.offer_decline', 'offer_id': o.id});
    notifyListeners();
  }

  // ---- friend calls

  /// The ring I started (set once the server confirms it).
  String? ringId;

  /// A friend calling me right now.
  IncomingRing? incoming;

  // This call came from a friend call, not the stranger queue: never fall
  // back to searching for strangers.
  bool _friendCall = false;

  /// The call (or the one that just ended) was with someone I called, or who
  /// called me, directly: "call again" rings them, not the stranger queue.
  bool get directCall => _friendCall;

  /// Calls a friend (or a public profile) directly. They must be online and
  /// taking calls; a video call also needs them to take video calls.
  void callFriend(Peer friend, {bool video = false}) {
    if (busy) return;
    _reset();
    peer = friend;
    ringId = null;
    _friendCall = true;
    this.video = video;
    phase = CallPhase.ringing;
    notifyListeners();
    _rt.send({'type': 'friend.call', 'user_id': friend.id, 'video': video});
  }

  /// Stops ringing a friend.
  void cancelRing() {
    if (phase != CallPhase.ringing) return;
    if (ringId != null) _rt.send({'type': 'ring.cancel', 'ring_id': ringId});
    // Someone the search found: cancelling ends the search too.
    if (_searchRing) _rt.send({'type': 'match.cancel'});
    ringId = null;
    _searchRing = false;
    _set(CallPhase.idle);
  }

  /// Picks up a friend's call. Ends a stranger search if one is running.
  void acceptIncoming() {
    final r = incoming;
    if (r == null) return;
    incoming = null;
    if (phase == CallPhase.connecting || phase == CallPhase.inCall) return;
    _rt.send({'type': 'ring.accept', 'ring_id': r.id});
    _reset();
    peer = r.from;
    video = r.video;
    _friendCall = true;
    _set(CallPhase.connecting);
  }

  void declineIncoming() {
    final r = incoming;
    if (r == null) return;
    incoming = null;
    _rt.send({'type': 'ring.decline', 'ring_id': r.id});
    notifyListeners();
  }

  void _ringFailed(String code) {
    ringId = null;
    errorCode = code;
    _set(CallPhase.error);
  }

  void cancelSearch() {
    _rt.send({'type': 'match.cancel'});
    offer = null;
    phase = CallPhase.idle;
    notifyListeners();
  }

  /// Ends the call here at once, then tells the server. Waiting for the
  /// server's call.ended left the call running whenever the socket had
  /// silently died (screen off, network switch): the audio is peer-to-peer
  /// and kept flowing. The server's call.ended, when it arrives, only fills in
  /// the official duration and gift totals.
  void hangUp() {
    if (phase == CallPhase.ringing) return cancelRing();
    final id = callId;
    if (id == null) return;
    _rt.send({'type': 'call.end', 'call_id': id});
    if (phase == CallPhase.connecting || phase == CallPhase.inCall) {
      _endLocally();
    }
  }

  Future<void> _endLocally() async {
    lastDuration = startedAt == null
        ? 0
        : DateTime.now().difference(startedAt!).inSeconds;
    endedByMe = true;
    lastGiftsEarned = lastGiftsReceived = lastGiftsSpent = lastGiftsSent = 0;
    lastReason = null;
    // Until the server's call.ended fills in the exact totals.
    lastTalkMinutes = paidMinutes;
    lastTalkSpent = iPay ? paidMinutes * rate : 0;
    lastTalkEarned = iPay ? 0 : earned;
    _disconnectedTimer?.cancel();
    _set(CallPhase.ended);
    await _collectStats();
    _diag('ended_local');
    await _closeMedia();
  }

  // After a reconnect the server confirms a live call with call.resumed. If
  // it doesn't, it no longer knows the call (e.g. it restarted and couldn't
  // restore it): gifts, friends and hang-up would all fail, so end it here.
  Timer? _resumeTimer;

  // Peer audio lost: end the call if it doesn't come back. Covers the other
  // side hanging up while our signaling socket is down.
  Timer? _disconnectedTimer;

  void backToIdle() {
    _reset();
    phase = CallPhase.idle;
    notifyListeners();
  }

  void toggleMute() {
    muted = !muted;
    for (final t in _mic?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
    notifyListeners();
  }

  /// Video call: turns my camera off (the other person sees nothing) or on.
  void toggleCamera() {
    cameraOn = !cameraOn;
    for (final t in _mic?.getVideoTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = cameraOn;
    }
    notifyListeners();
  }

  /// Video call on a phone: front or back camera.
  Future<void> switchCamera() async {
    final tracks = _mic?.getVideoTracks() ?? <MediaStreamTrack>[];
    if (tracks.isEmpty || kIsWeb) return;
    try {
      await Helper.switchCamera(tracks.first);
      frontCamera = !frontCamera;
      notifyListeners();
    } catch (e) {
      debugPrint('switch camera: $e');
    }
  }

  Future<void> toggleSpeaker() async {
    speaker = !speaker;
    if (!kIsWeb) {
      await Helper.setSpeakerphoneOn(
        speaker,
      ); // browsers choose the output device
    }
    notifyListeners();
  }

  Future<void> _onMessage(Map<String, dynamic> m) async {
    switch (m['type']) {
      case 'match.found':
        await _onMatched(m);
      case 'match.timeout':
        if (phase == CallPhase.searching) _set(CallPhase.noMatch);
      case 'match.retry':
        // A friend call that couldn't be set up: don't search for strangers.
        if (_friendCall && phase == CallPhase.connecting && callId == null) {
          _ringFailed('ring_gone');
          return;
        }
        // Our partner dropped before the call was set up: keep searching.
        if (_prefs != null && phase == CallPhase.searching) {
          _startSearch(_prefs!);
        }
      case 'match.error':
        // A stray duplicate request while we're already connected: not an error for the user.
        if (m['code'] == 'already_in_call' &&
            (phase == CallPhase.connecting || phase == CallPhase.inCall)) {
          return;
        }
        errorCode = m['code'];
        _set(CallPhase.error);
      case 'match.offer':
        if (phase == CallPhase.searching) {
          offer = MatchOffer(
            m['offer_id'],
            Peer.fromJson(Map<String, dynamic>.from(m['peer'])),
            (m['rate_per_minute'] as num?)?.toInt() ?? 0,
          );
          notifyListeners();
        } else {
          _rt.send({'type': 'match.offer_decline', 'offer_id': m['offer_id']});
        }
      case 'match.offer_ended':
        if (offer?.id == m['offer_id']) {
          offer = null;
          notifyListeners();
        }
      case 'ring.outgoing' when m['matched'] == true:
        // The search found someone ready to receive calls and is ringing them.
        if (phase == CallPhase.searching) {
          offer = null;
          ringId = m['ring_id'];
          peer = Peer.fromJson(Map<String, dynamic>.from(m['peer']));
          video = false;
          _friendCall = true;
          _searchRing = true;
          _set(CallPhase.ringing);
        } else {
          _rt.send({'type': 'ring.cancel', 'ring_id': m['ring_id']});
        }
      case 'ring.outgoing':
        if (phase == CallPhase.ringing && ringId == null) {
          ringId = m['ring_id'];
          notifyListeners();
        } else {
          // Cancelled here before the server confirmed it.
          _rt.send({'type': 'ring.cancel', 'ring_id': m['ring_id']});
        }
      case 'ring.error':
        if (phase == CallPhase.ringing) _ringFailed(m['code'] ?? '');
      case 'ring.accepted':
        if (phase == CallPhase.ringing && m['ring_id'] == ringId) {
          _searchRing = false;
          _set(CallPhase.connecting);
        }
      case 'ring.incoming':
        incoming = IncomingRing(
          m['ring_id'],
          Peer.fromJson(Map<String, dynamic>.from(m['from'])),
          rate: (m['rate_per_minute'] as num?)?.toInt() ?? 0,
          friend: m['friend'] != false,
          video: m['video'] == true,
        );
        notifyListeners();
      case 'ring.ended':
        final id = m['ring_id'];
        if (incoming?.id == id) {
          incoming = null;
          notifyListeners();
        } else if (_searchRing && phase == CallPhase.ringing && ringId == id) {
          // They didn't pick up: the server searches on (match.searching).
          ringId = null;
          peer = null;
          _searchRing = false;
          _friendCall = false;
          _set(
            m['reason'] == 'cancelled' ? CallPhase.idle : CallPhase.searching,
          );
        } else if (phase == CallPhase.ringing &&
            (ringId == null || ringId == id)) {
          if (m['reason'] != 'cancelled') _ringFailed('ring_${m['reason']}');
        } else if (_friendCall &&
            phase == CallPhase.connecting &&
            callId == null) {
          _ringFailed('ring_gone');
        }
      case 'signal':
        if (m['call_id'] == callId) {
          await _onSignal(Map<String, dynamic>.from(m['data']));
        }
      case 'gift.sent':
        if (m['call_id'] == callId) {
          _reactions.add(_giftReaction(m, mine: true));
        }
      case 'gift.received':
        if (m['call_id'] == callId) {
          _reactions.add(_giftReaction(m, mine: false));
        }
      case 'gift.dismissed':
        if (m['call_id'] == callId) _giftDismissed.add(null);
      case 'gift.error':
        if (m['call_id'] == callId) _giftErrors.add(m['code'] ?? 'error');
      case 'call.react':
        if (m['call_id'] == callId && reactionEmojis.contains(m['emoji'])) {
          _reactions.add(Reaction(m['emoji'] as String, mine: false));
        }
      case 'call.billing':
        if (m['call_id'] == callId) {
          int n(String k) => (m[k] as num?)?.toInt() ?? 0;
          paidMinutes = n('minutes');
          if (m['balance'] != null) balance = n('balance');
          if (m['earned'] != null) earned = n('earned');
          final until = m['paid_until'];
          if (until is String) paidUntil = DateTime.tryParse(until)?.toLocal();
          notifyListeners();
        }
      case 'call.video_request':
        if (m['call_id'] == callId && phase == CallPhase.inCall) {
          videoAsked = (
            rate: (m['rate_per_minute'] as num?)?.toInt() ?? 0,
            iPay: m['i_pay'] == true,
          );
          notifyListeners();
        }
      case 'call.video_declined':
        if (m['call_id'] == callId && videoAsking) {
          videoAsking = false;
          notifyListeners();
          _videoDeclined.add(null);
        }
      case 'call.video_on':
        if (m['call_id'] == callId && !video) {
          await _turnOnVideo((m['rate_per_minute'] as num?)?.toInt() ?? rate);
        }
      case 'call.started':
        if (m['call_id'] == callId) {
          startedAt = DateTime.now();
          maxSeconds = (m['max_seconds'] as num?)?.toInt() ?? 0;
          _set(CallPhase.inCall);
        }
      case 'call.ended':
        if (m['call_id'] == callId) {
          _disconnectedTimer?.cancel();
          // Not live any more = we already ended it here with hangUp().
          final wasLive =
              phase == CallPhase.connecting || phase == CallPhase.inCall;
          lastDuration = (m['duration_seconds'] as num).toInt();
          endedByMe = !wasLive || m['ended_by_me'] == true;
          int n(String k) => (m[k] as num?)?.toInt() ?? 0;
          lastGiftsEarned = n('gifts_earned');
          lastGiftsReceived = n('gifts_received');
          lastGiftsSpent = n('gifts_spent');
          lastGiftsSent = n('gifts_sent');
          lastReason = m['reason'];
          lastTalkMinutes = n('talk_minutes');
          lastTalkSpent = n('talk_spent');
          lastTalkEarned = n('talk_earned');
          // Phase first: closing the peer connection below fires its
          // "closed" state, which must not look like a hang-up from us.
          _set(CallPhase.ended);
          if (wasLive) {
            await _collectStats();
            _diag('ended');
            await _closeMedia();
          }
        }
      case 'ws.connected':
        _resumeTimer?.cancel();
        if (phase == CallPhase.inCall) {
          _resumeTimer = Timer(const Duration(seconds: 5), () {
            if (phase == CallPhase.inCall) _endLocally();
          });
        }
      case 'call.resumed':
        if (m['call_id'] == callId) _resumeTimer?.cancel();
        // The server still has a live call for us. If this app instance doesn't
        // know it (app was closed/reloaded mid-call), hang it up so we can search again.
        // Also when we already hung up here but the call.end never reached
        // the server (sent into a dead socket).
        if (m['call_id'] != callId ||
            (phase != CallPhase.connecting && phase != CallPhase.inCall)) {
          _rt.send({'type': 'call.end', 'call_id': m['call_id']});
        }
      case 'session.replaced':
        // Another tab/device took over this account; anything here is over.
        if (busy) {
          await _closeMedia();
          _reset();
          _set(CallPhase.idle);
        }
      case 'ws.disconnected':
        if (phase == CallPhase.searching) _set(CallPhase.noMatch);
    }
  }

  Future<void> _onMatched(Map<String, dynamic> m) async {
    callId = m['call_id'];
    peer = Peer.fromJson(Map<String, dynamic>.from(m['peer']));
    commonLanguages = List<String>.from(m['common_languages'] ?? const []);
    peerLanguages = List<String>.from(m['peer_languages'] ?? const []);
    maxSeconds = (m['max_seconds'] as num?)?.toInt() ?? 0;
    rate = (m['rate_per_minute'] as num?)?.toInt() ?? 0;
    iPay = m['i_pay'] == true;
    video = m['video'] == true;
    if (video) speaker = true; // video calls are held away from the ear
    _isCaller = m['role'] == 'caller';
    _set(CallPhase.connecting);

    try {
      final ice = List<Map<String, dynamic>>.from(
        (m['ice_servers'] as List? ?? []).map(
          (e) => Map<String, dynamic>.from(e),
        ),
      );
      final myCall = callId;
      _remoteAudio = RTCVideoRenderer();
      await _remoteAudio!.initialize();
      final mic = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': video
            ? {
                'facingMode': 'user',
                'width': {'ideal': 640},
                'height': {'ideal': 480},
                'frameRate': {'ideal': 24},
              }
            : false,
      });
      if (callId != myCall || !busy) {
        // The call ended while the permission prompt was open.
        for (final t in mic.getTracks()) {
          await t.stop();
        }
        return;
      }
      _mic = mic;
      if (video) {
        localVideo = RTCVideoRenderer();
        await localVideo!.initialize();
        localVideo!.srcObject = mic;
      }
      _pc = await createPeerConnection({
        'iceServers': ice,
        'sdpSemantics': 'unified-plan',
      });
      for (final t in _mic!.getTracks()) {
        await _pc!.addTrack(t, _mic!);
      }
      if (!kIsWeb) await Helper.setSpeakerphoneOn(speaker);

      _pc!.onTrack = (e) async {
        if (e.track.kind == 'video') {
          remoteVideoReady = true;
          notifyListeners();
        }
        if (e.streams.isNotEmpty) {
          // Video added to a running call: set it again so it shows.
          if (e.track.kind == 'video') _remoteAudio?.srcObject = null;
          _remoteAudio?.srcObject = e.streams.first;
        } else {
          // Sender didn't attach a stream id: wrap the bare tracks.
          _remoteStream ??= await createLocalMediaStream('remote');
          await _remoteStream!.addTrack(e.track);
          _remoteAudio?.srcObject = _remoteStream;
        }
      };
      _pc!.onIceCandidate = (c) {
        if (c.candidate == null) return;
        _signal({
          'candidate': c.candidate,
          'sdpMid': c.sdpMid,
          'sdpMLineIndex': c.sdpMLineIndex,
        });
      };
      _pc!.onIceConnectionState = (s) {
        iceState = s.name.replaceFirst('RTCIceConnectionState', '');
        _diag('ice');
        notifyListeners();
      };
      _pc!.onConnectionState = (s) {
        if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected &&
            !_reportedConnected) {
          _reportedConnected = true;
          _rt.send({'type': 'call.connected', 'call_id': callId});
        } else if ((s == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
                s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) &&
            (phase == CallPhase.connecting || phase == CallPhase.inCall)) {
          hangUp();
        }
        // "disconnected" often recovers by itself (network blip); if it
        // doesn't within 10 s the other side is gone, e.g. they hung up.
        _disconnectedTimer?.cancel();
        if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
          _disconnectedTimer = Timer(const Duration(seconds: 10), () {
            if (phase == CallPhase.inCall) hangUp();
          });
        }
      };

      _ready = true;
      _startDiag();
      if (_isCaller) {
        final offer = await _pc!.createOffer({
          'offerToReceiveAudio': true,
          'offerToReceiveVideo': video,
        });
        await _pc!.setLocalDescription(offer);
        _signal({'sdp': offer.sdp, 'type': offer.type});
      }
      final early = List.of(_earlySignals);
      _earlySignals.clear();
      for (final d in early) {
        await _onSignal(d);
      }
    } catch (e) {
      debugPrint('webrtc setup failed: $e');
      mediaError = '$e';
      _diag('setup_failed');
      hangUp();
    }
  }

  void _startDiag() {
    _diagTimer?.cancel();
    _diagTicks = 0;
    _diagTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      _diagTicks++;
      await _collectStats();
      // Report at ~3, 9, 15, 30 s, then every minute.
      if (const {1, 3, 5, 10}.contains(_diagTicks) || _diagTicks % 20 == 0) {
        _diag('periodic');
      }
    });
  }

  Future<void> _collectStats() async {
    final pc = _pc;
    if (pc == null) return;
    try {
      final reports = await pc.getStats();
      final byId = {for (final r in reports) r.id: r};
      var inB = 0, outB = 0;
      var r0 = route;
      for (final r in reports) {
        final v = r.values;
        if (r.type == 'inbound-rtp' &&
            (v['kind'] ?? v['mediaType']) == 'audio') {
          inB += (v['bytesReceived'] as num?)?.toInt() ?? 0;
        } else if (r.type == 'outbound-rtp' &&
            (v['kind'] ?? v['mediaType']) == 'audio') {
          outB += (v['bytesSent'] as num?)?.toInt() ?? 0;
        } else if (r.type == 'candidate-pair' &&
            v['state'] == 'succeeded' &&
            (v['nominated'] == true || v['selected'] == true)) {
          final local = byId[v['localCandidateId']];
          final remote = byId[v['remoteCandidateId']];
          r0 =
              '${local?.values['candidateType'] ?? '?'}/${remote?.values['candidateType'] ?? '?'}';
        }
      }
      audioFlowing = inB > _lastBytesIn;
      _lastBytesIn = inB;
      bytesIn = inB;
      bytesOut = outB;
      route = r0;
      notifyListeners();
    } catch (_) {}
  }

  void _diag(String event) {
    if (callId == null) return;
    _rt.send({
      'type': 'call.diag',
      'call_id': callId,
      'data': {
        'event': event,
        'role': _isCaller ? 'caller' : 'callee',
        'web': kIsWeb,
        'ice': iceState,
        'route': route,
        'bytes_in': bytesIn,
        'bytes_out': bytesOut,
        'flowing': audioFlowing,
        'mic_tracks': _mic?.getAudioTracks().length ?? 0,
        'muted': muted,
        'remote_attached': _remoteAudio?.srcObject != null,
        if (mediaError != null) 'error': mediaError,
      },
    });
  }

  Future<void> _onSignal(Map<String, dynamic> d) async {
    final pc = _pc;
    if (!_ready || pc == null || (_videoPending && d['sdp'] != null)) {
      _earlySignals.add(d);
      return;
    }
    if (d['sdp'] != null) {
      await pc.setRemoteDescription(RTCSessionDescription(d['sdp'], d['type']));
      _remoteSet = true;
      for (final c in _pendingCandidates) {
        await pc.addCandidate(c);
      }
      _pendingCandidates.clear();
      if (d['type'] == 'offer') {
        final answer = await pc.createAnswer({'offerToReceiveAudio': true});
        await pc.setLocalDescription(answer);
        _signal({'sdp': answer.sdp, 'type': answer.type});
      }
    } else if (d['candidate'] != null) {
      final c = RTCIceCandidate(
        d['candidate'],
        d['sdpMid'],
        (d['sdpMLineIndex'] as num?)?.toInt(),
      );
      if (_remoteSet) {
        await pc.addCandidate(c);
      } else {
        _pendingCandidates.add(c);
      }
    }
  }

  void _signal(Map<String, dynamic> data) =>
      _rt.send({'type': 'signal', 'call_id': callId, 'data': data});

  void _set(CallPhase p) {
    phase = p;
    notifyListeners();
  }

  // Every state change passes here, so the ringtone (a friend calling me)
  // and the ringback (I'm calling a friend) start and stop with the state.
  @override
  void notifyListeners() {
    if (incoming != null && phase != CallPhase.inCall) {
      Sounds.loop(Sounds.ring);
    } else if (phase == CallPhase.ringing) {
      Sounds.loop(Sounds.ringback);
    } else {
      Sounds.stopLoop();
    }
    super.notifyListeners();
  }

  Future<void> _closeMedia() async {
    _diagTimer?.cancel();
    _diagTimer = null;
    try {
      for (final t in _mic?.getTracks() ?? <MediaStreamTrack>[]) {
        await t.stop();
      }
      await _mic?.dispose();
      await _pc?.close();
      _remoteAudio?.srcObject = null;
      await _remoteAudio?.dispose();
      localVideo?.srcObject = null;
      await localVideo?.dispose();
      await _remoteStream?.dispose();
    } catch (_) {}
    _mic = null;
    _pc = null;
    _remoteAudio = null;
    localVideo = null;
    _remoteStream = null;
    remoteVideoReady = false;
  }

  void _reset() {
    _closeMedia();
    offer = null;
    _searchRing = false;
    callId = null;
    errorCode = null;
    startedAt = null;
    maxSeconds = 0;
    rate = 0;
    iPay = false;
    paidMinutes = balance = earned = 0;
    paidUntil = null;
    lowBalanceWarnedAt = 0;
    lastReason = null;
    lastTalkMinutes = lastTalkSpent = lastTalkEarned = 0;
    muted = false;
    if (video) speaker = false; // a video call turned it on
    video = false;
    videoAsking = false;
    videoAsked = null;
    _videoPending = false;
    cameraOn = true;
    frontCamera = true;
    _reportedConnected = false;
    _remoteSet = false;
    _pendingCandidates.clear();
    _ready = false;
    _earlySignals.clear();
    iceState = '';
    route = '';
    bytesIn = bytesOut = _lastBytesIn = 0;
    audioFlowing = false;
    mediaError = null;
  }

  @override
  void dispose() {
    _sub.cancel();
    _reactions.close();
    _giftErrors.close();
    _videoDeclined.close();
    _giftDismissed.close();
    _closeMedia();
    super.dispose();
  }
}

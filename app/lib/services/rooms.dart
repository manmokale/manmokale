import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import '../config.dart';
import 'api.dart';
import 'call_service.dart' show Reaction;
import 'realtime.dart';
import 'sounds.dart';
import 'wallet.dart' show GiftItem;

/// A live chat message in my room. Kept only in memory, while I'm in the
/// room: the server doesn't store chat.
class RoomChat {
  RoomChat({
    required this.id,
    required this.fromId,
    required this.fromName,
    this.avatarUrl,
    required this.text,
  });
  final String id, fromId, fromName, text;
  final String? avatarUrl;
}

/// A gift sent in my room: who to whom, and what.
class RoomGift {
  RoomGift({
    required this.fromId,
    required this.fromName,
    required this.toId,
    required this.toName,
    required this.gift,
  });
  final String fromId, fromName, toId, toName;
  final GiftItem gift;
}

/// Someone in a room (or its host, or a speaker on a room's card).
class RoomPerson {
  RoomPerson(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'];
  String get name => json['name'] ?? '';
  String? get avatarUrl => json['avatar_url'];
  String get role => json['role'] ?? 'listener';
  bool get handRaised => json['hand_raised'] == true;
  bool get isHost => role == 'host';
  bool get isCohost => role == 'cohost';

  /// Runs the room: the host or a co-host.
  bool get isManager => isHost || isCohost;
  bool get canSpeak => role != 'listener';
}

/// A live room: in the list (count, a few speakers) or open (everyone in it).
class RoomInfo {
  RoomInfo(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'];
  String get title => json['title'] ?? '';

  /// free | once | minute
  String get feeKind => json['fee_kind'] ?? 'free';
  int get fee => (json['fee'] as num?)?.toInt() ?? 0;
  bool get live => json['status'] == 'live';
  RoomPerson get host => RoomPerson(Map<String, dynamic>.from(json['host']));
  int get count => (json['count'] as num?)?.toInt() ?? 0;
  List<RoomPerson> get speakers => [
    for (final p in json['speakers'] ?? const [])
      RoomPerson(Map<String, dynamic>.from(p)),
  ];
  List<RoomPerson> get members => [
    for (final p in json['members'] ?? const [])
      RoomPerson(Map<String, dynamic>.from(p)),
  ];

  /// open: anyone joins; approval: people ask, a host lets them in.
  String get access => json['access'] ?? 'open';
  bool get needsApproval => access == 'approval';

  /// The most people in it at once.
  int get max => (json['max'] as num?)?.toInt() ?? 100;
  bool get full => count >= max;

  /// People asking to join (sent to hosts and co-hosts only).
  List<RoomPerson> get requests => [
    for (final p in json['requests'] ?? const [])
      RoomPerson(Map<String, dynamic>.from(p)),
  ];

  /// Gifts sent in the room: the total (paise) and the top gifters.
  int get giftsTotal => (json['gifts_total'] as num?)?.toInt() ?? 0;
  List<RoomPerson> get topGifters => [
    for (final p in json['top_gifters'] ?? const [])
      RoomPerson(Map<String, dynamic>.from(p)),
  ];
}

/// Someone who sent gifts in a room, and how much in all.
class RoomGifter {
  RoomGifter(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'];
  String get name => json['name'] ?? '';
  String? get avatarUrl => json['avatar_url'];
  int get total => (json['total'] as num?)?.toInt() ?? 0;
  int get count => (json['count'] as num?)?.toInt() ?? 0;
}

/// Rooms: the list of live rooms, and the one I'm in. Audio and video go
/// through LiveKit; the backend says who may be in which room and as what, and pushes
/// changes over the socket (room.updated, room.role, room.removed,
/// room.ended, room.charged).
class RoomsService extends ChangeNotifier {
  RoomsService(this._api, this._rt) {
    _sub = _rt.messages.listen(_onMessage);
    _watchLinks();
  }
  final Api _api;
  final Realtime _rt;
  late final StreamSubscription _sub;
  StreamSubscription? _links;

  /// A room link the app was opened with (or got while open), waiting to be
  /// opened once signed in: the room's id.
  String? pendingLink;

  /// The room id in a room link (…/r/ROOM_ID), if [u] is one.
  static String? roomIdFrom(Uri u) {
    final s = u.pathSegments;
    if (s.length == 2 && s[0] == 'r' && _uuid.hasMatch(s[1])) return s[1];
    return null;
  }

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  void _watchLinks() {
    if (kIsWeb) {
      pendingLink = roomIdFrom(Uri.base);
      // Show the plain address: a reload shouldn't open the room again.
      if (pendingLink != null) {
        SystemNavigator.routeInformationUpdated(
          uri: Uri(path: '/'),
          replace: true,
        );
      }
      return;
    }
    final links = AppLinks();
    void got(Uri u) {
      final id = roomIdFrom(u);
      if (id == null) return;
      pendingLink = id;
      notifyListeners();
    }

    links
        .getInitialLink()
        .then((u) {
          if (u != null) got(u);
        })
        .catchError((_) {});
    _links = links.uriLinkStream.listen(got, onError: (_) {});
  }

  final _reactions = StreamController<Reaction>.broadcast();
  final _gifts = StreamController<RoomGift>.broadcast();
  DateTime _lastReact = DateTime(0);

  /// Emojis and gifts floating up in my room (mine too), for ReactionLayer.
  Stream<Reaction> get reactions => _reactions.stream;

  /// Gifts sent in my room, for a banner saying who sent what to whom.
  Stream<RoomGift> get gifts => _gifts.stream;

  /// Sends an emoji to everyone in my room (and shows it here).
  void react(String emoji) {
    final id = current?.id;
    if (id == null) return;
    final now = DateTime.now();
    if (now.difference(_lastReact) < const Duration(milliseconds: 200)) return;
    _lastReact = now;
    _reactions.add(Reaction(emoji, mine: true));
    _api.post('/v1/rooms/$id/react', {'emoji': emoji}).catchError((_) {});
  }

  /// Sends [giftId] to [to] (someone speaking), paid now. Returns my balance.
  Future<int> sendGift(
    RoomPerson to,
    String giftId,
    String myId,
    String myName,
  ) async {
    final id = current?.id;
    if (id == null) throw StateError('not in a room');
    final d = await _api.post('/v1/rooms/$id/gift', {
      'gift_id': giftId,
      'to': to.id,
    });
    final g = Map<String, dynamic>.from(d['gift']);
    final item = GiftItem(
      g['gift_id'],
      g['emoji'],
      (g['price'] as num).toInt(),
    );
    _reactions.add(Reaction(item.emoji, mine: true, gift: item));
    _gifts.add(
      RoomGift(
        fromId: myId,
        fromName: myName,
        toId: to.id,
        toName: to.name,
        gift: item,
      ),
    );
    return (d['balance'] as num).toInt();
  }

  /// Takes the waiting room link, if any.
  String? takeLink() {
    final id = pendingLink;
    pendingLink = null;
    return id;
  }

  /// Who has sent gifts in my room, the most generous first.
  Future<List<RoomGifter>> gifters() async {
    final id = current?.id;
    if (id == null) return [];
    final d = await _api.get('/v1/rooms/$id/gifts');
    return [
      for (final g in d['gifters'] ?? const [])
        RoomGifter(Map<String, dynamic>.from(g)),
    ];
  }

  /// One room as it is now.
  Future<RoomInfo> fetch(String id) async =>
      RoomInfo(Map<String, dynamic>.from(await _api.get('/v1/rooms/$id')));

  /// Live rooms (null until loaded). [disabled]: the server has rooms off.
  List<RoomInfo>? rooms;
  bool disabled = false;

  /// The room I'm in, my role in it, and the audio connection.
  RoomInfo? current;
  String role = 'listener';
  lk.Room? _lk;
  lk.EventsListener<lk.RoomEvent>? _events;
  bool connecting = false;
  bool micOn = false;
  bool camOn = false;
  bool frontCamera = true;

  /// Who is talking right now (user ids).
  Set<String> speaking = {};

  /// Speaker view: whose turn it is on screen (the one talking, kept a
  /// moment after they stop so the screen doesn't flicker).
  String? focusId;
  DateTime _focusAt = DateTime(0);

  /// speaker (only who is talking) | grid (everyone who can talk).
  String layout = 'speaker';

  void setLayout(String l) {
    layout = l;
    notifyListeners();
  }

  /// Live chat in my room, oldest first (the last 200).
  final List<RoomChat> chat = [];
  int _chatSeq = 0;

  /// Sends a chat message to everyone in my room now.
  Future<void> sendChat(
    String text,
    String myId,
    String myName,
    String? myAvatar,
  ) async {
    final id = current?.id;
    text = text.trim();
    if (id == null || text.isEmpty) return;
    _addChat(
      RoomChat(
        id: 'me${_chatSeq++}',
        fromId: myId,
        fromName: myName,
        avatarUrl: myAvatar,
        text: text,
      ),
    );
    await _api.post('/v1/rooms/$id/chat', {'text': text});
  }

  void _addChat(RoomChat m) {
    chat.add(m);
    if (chat.length > 200) chat.removeRange(0, chat.length - 200);
    notifyListeners();
  }

  /// Web: the browser blocked sound until the next tap.
  bool needsTapForAudio = false;

  /// Per-minute rooms: paid up to here.
  DateTime? paidUntil;

  /// Why I'm out of the room I was in (host_left, host_ended, kicked,
  /// no_money, connection): the room screen shows it once and clears it.
  String? exitReason;

  bool get inRoom => current != null;
  bool get canSpeak => role != 'listener';
  bool get isManager => role == 'host' || role == 'cohost';

  /// The link that opens room [id] (the web app; the phone apps too, where
  /// they handle it).
  static String link(String id) => AppConfig.webLink('/r/$id');

  /// The camera picture of [userId] in my room, if they have it on.
  lk.VideoTrack? videoOf(String userId) {
    final room = _lk;
    if (room == null) return null;
    final lk.Participant? p = room.localParticipant?.identity == userId
        ? room.localParticipant
        : room.remoteParticipants.values
              .where((r) => r.identity == userId)
              .firstOrNull;
    if (p == null) return null;
    for (final pub in p.videoTrackPublications) {
      final t = pub.track;
      if (t is lk.VideoTrack && !pub.muted) return t;
    }
    return null;
  }

  /// Loads the live rooms.
  Future<void> refresh() async {
    try {
      final d = await _api.get('/v1/rooms');
      rooms = [
        for (final r in d['rooms'] ?? const [])
          RoomInfo(Map<String, dynamic>.from(r)),
      ];
      disabled = false;
    } on ApiException catch (e) {
      if (e.code != 'rooms_disabled') rethrow;
      disabled = true;
      rooms = [];
    }
    notifyListeners();
  }

  /// Starts a room that I host, and joins it.
  Future<void> create(
    String title,
    String feeKind,
    int fee, {
    String access = 'open',
  }) async {
    final d = await _api.post('/v1/rooms', {
      'title': title,
      'fee_kind': feeKind,
      'fee': fee,
      'access': access,
    });
    await _enter(Map<String, dynamic>.from(d));
  }

  /// Joins a room, paying what [fee] says (the fee I agreed to). Returns my
  /// balance when something was charged. A room that needs approval may
  /// only take my request: then [waitingFor] is set and I'm not in yet.
  Future<int?> join(String roomId, int fee) async {
    final d = Map<String, dynamic>.from(
      await _api.post('/v1/rooms/$roomId/join', {'fee': fee}),
    );
    if (d['pending'] == true) {
      waitingFor = (id: roomId, fee: fee);
      notifyListeners();
      return null;
    }
    if (waitingFor?.id == roomId) waitingFor = null;
    await _enter(d);
    return (d['balance'] as num?)?.toInt();
  }

  /// The approval room I've asked to join, and the fee I agreed to.
  ({String id, int fee})? waitingFor;

  final _approvals = StreamController<({String id, int fee})>.broadcast();
  final _notices =
      StreamController<({String key, Map<String, String> args})>.broadcast();

  /// My request to join was approved: join now (the app opens the room).
  Stream<({String id, int fee})> get approvals => _approvals.stream;

  /// Things to tell me in a snackbar: a string key and its values.
  Stream<({String key, Map<String, String> args})> get notices =>
      _notices.stream;

  /// Takes back my request to join.
  Future<void> cancelRequest() async {
    final w = waitingFor;
    waitingFor = null;
    notifyListeners();
    if (w != null) {
      try {
        await _api.post('/v1/rooms/${w.id}/leave');
      } catch (_) {}
    }
  }

  /// Host or co-host: lets someone asking in, or not.
  Future<void> answerRequest(String userId, bool approve) async {
    final id = current?.id;
    if (id != null) {
      await _api.post(
        '/v1/rooms/$id/requests/$userId/${approve ? 'approve' : 'reject'}',
      );
    }
  }

  /// Host or co-host: turns down someone's raised hand.
  Future<void> lowerHand(String userId) async {
    final id = current?.id;
    if (id != null) await _api.post('/v1/rooms/$id/members/$userId/lower');
  }

  Future<void> _enter(Map<String, dynamic> d) async {
    if (current != null && current!.id != d['room']['id']) await _close();
    current = RoomInfo(Map<String, dynamic>.from(d['room']));
    focusId ??= current!.host.id;
    role = d['role'] ?? 'listener';
    paidUntil = d['paid_until'] == null
        ? null
        : DateTime.parse(d['paid_until']).toLocal();
    exitReason = null;
    if (_lk != null) {
      notifyListeners();
      return; // already connected (rejoining the same room)
    }
    connecting = true;
    notifyListeners();
    final room = lk.Room(
      roomOptions: const lk.RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        defaultCameraCaptureOptions: lk.CameraCaptureOptions(
          params: lk.VideoParametersPresets.h540_169,
        ),
        defaultAudioCaptureOptions: lk.AudioCaptureOptions(
          noiseSuppression: true,
          echoCancellation: true,
          autoGainControl: true,
        ),
      ),
    );
    final events = room.createListener();
    events
      ..on<lk.ActiveSpeakersChangedEvent>((e) {
        speaking = {for (final p in e.speakers) p.identity};
        // The loudest comes first; move the screen to them unless the one on
        // it is still talking, or only just took it.
        if (e.speakers.isNotEmpty) {
          final loudest = e.speakers.first.identity;
          final now = DateTime.now();
          if (loudest != focusId &&
              !speaking.contains(focusId) &&
              now.difference(_focusAt) > const Duration(milliseconds: 1500)) {
            focusId = loudest;
            _focusAt = now;
          } else if (focusId == null) {
            focusId = loudest;
            _focusAt = now;
          }
        }
        notifyListeners();
      })
      // Cameras going on and off: redraw the tiles.
      ..on<lk.TrackSubscribedEvent>((_) => notifyListeners())
      ..on<lk.TrackUnsubscribedEvent>((_) => notifyListeners())
      ..on<lk.TrackMutedEvent>((_) => notifyListeners())
      ..on<lk.TrackUnmutedEvent>((_) => notifyListeners())
      ..on<lk.LocalTrackPublishedEvent>((_) => notifyListeners())
      ..on<lk.LocalTrackUnpublishedEvent>((_) => notifyListeners())
      ..on<lk.AudioPlaybackStatusChanged>((e) {
        needsTapForAudio = !e.isPlaying;
        notifyListeners();
      })
      ..on<lk.RoomDisconnectedEvent>((e) {
        // The server ended it or removed me (it also says why on the socket),
        // or the connection is gone for good.
        if (current != null && _lk == room) {
          exitReason ??= 'connection';
          _close(callServer: true);
        }
      });
    _lk = room;
    _events = events;
    try {
      await room.connect(d['url'], d['token']);
      needsTapForAudio = !room.canPlaybackAudio;
      // The host starts talking; others start muted.
      if (role == 'host') await setMic(true);
    } catch (e) {
      await _close(callServer: true);
      rethrow;
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  /// Web: start sound after a tap (browsers block it until one).
  Future<void> startAudio() async {
    await _lk?.startAudio();
    needsTapForAudio = !(_lk?.canPlaybackAudio ?? true);
    notifyListeners();
  }

  Future<void> setMic(bool on) async {
    final p = _lk?.localParticipant;
    if (p == null || (on && !canSpeak)) return;
    await p.setMicrophoneEnabled(on);
    micOn = on;
    notifyListeners();
  }

  Future<void> setCamera(bool on) async {
    final p = _lk?.localParticipant;
    if (p == null || (on && !canSpeak)) return;
    await p.setCameraEnabled(
      on,
      cameraCaptureOptions: lk.CameraCaptureOptions(
        cameraPosition: frontCamera
            ? lk.CameraPosition.front
            : lk.CameraPosition.back,
        params: lk.VideoParametersPresets.h540_169,
      ),
    );
    camOn = on;
    notifyListeners();
  }

  /// Front camera to back and back again.
  Future<void> switchCamera() async {
    final pubs = _lk?.localParticipant?.videoTrackPublications ?? const [];
    final track = pubs.map((p) => p.track).whereType<lk.LocalVideoTrack>();
    if (track.isEmpty) return;
    frontCamera = !frontCamera;
    await track.first.setCameraPosition(
      frontCamera ? lk.CameraPosition.front : lk.CameraPosition.back,
    );
    notifyListeners();
  }

  /// Leaves the room I'm in (the last host or co-host leaving ends it).
  Future<void> leave() async {
    final id = current?.id;
    await _close();
    if (id != null) {
      try {
        await _api.post('/v1/rooms/$id/leave');
      } catch (_) {}
    }
  }

  /// Host or co-host: ends the room for everyone.
  Future<void> end() async {
    final id = current?.id;
    if (id == null) return;
    await _api.post('/v1/rooms/$id/end');
    await _close();
  }

  Future<void> raiseHand(bool up) async {
    final id = current?.id;
    if (id != null) await _api.post('/v1/rooms/$id/hand', {'up': up});
  }

  /// Host or co-host: makes someone a speaker or a listener (only the host
  /// makes co-hosts); or I step down myself.
  Future<void> setRole(String userId, String role) async {
    final id = current?.id;
    if (id != null) {
      await _api.post('/v1/rooms/$id/members/$userId/role', {'role': role});
    }
  }

  /// Host or co-host: removes someone (they can't come back).
  Future<void> kick(String userId) async {
    final id = current?.id;
    if (id != null) await _api.post('/v1/rooms/$id/members/$userId/kick');
  }

  /// Disconnects from the audio and forgets the room. callServer: also tell
  /// the backend I left (when the connection dropped by itself).
  Future<void> _close({bool callServer = false}) async {
    final room = _lk, events = _events, id = current?.id;
    _lk = null;
    _events = null;
    current = null;
    role = 'listener';
    micOn = false;
    camOn = false;
    frontCamera = true;
    speaking = {};
    focusId = null;
    chat.clear();
    paidUntil = null;
    needsTapForAudio = false;
    connecting = false;
    notifyListeners();
    await events?.dispose();
    await room?.disconnect();
    await room?.dispose();
    if (callServer && id != null) {
      try {
        await _api.post('/v1/rooms/$id/leave');
      } catch (_) {}
    }
    refresh().catchError((_) {});
  }

  void _onMessage(Map<String, dynamic> m) {
    final id = m['room_id'] ?? (m['room'] is Map ? m['room']['id'] : null);
    // The room I'm waiting to be let into.
    final w = waitingFor;
    if (w != null && id == w.id) {
      switch (m['type']) {
        case 'room.approved':
          waitingFor = null;
          notifyListeners();
          _approvals.add(w);
          return;
        case 'room.request_rejected':
          waitingFor = null;
          notifyListeners();
          _notices.add((key: 'room_request_rejected', args: const {}));
          return;
        case 'room.ended':
          waitingFor = null;
          notifyListeners();
          _notices.add((key: 'room_ended', args: const {}));
          return;
      }
    }
    if (current == null || id != current!.id) return;
    switch (m['type']) {
      case 'room.updated':
        current = RoomInfo(Map<String, dynamic>.from(m['room']));
        notifyListeners();
      case 'room.role':
        role = m['role'] ?? 'listener';
        if (!canSpeak && micOn) setMic(false);
        if (!canSpeak && camOn) setCamera(false);
        notifyListeners();
      // Hosts hear when someone asks to join or raises a hand.
      case 'room.request' || 'room.hand':
        final user = Map<String, dynamic>.from(m['user'] ?? const {});
        Sounds.chime();
        _notices.add((
          key: m['type'] == 'room.request'
              ? 'room_new_request'
              : 'room_new_hand',
          args: {'name': user['name'] ?? ''},
        ));
      case 'room.hand_rejected':
        _notices.add((key: 'room_hand_rejected', args: const {}));
      case 'room.chat':
        final from = Map<String, dynamic>.from(m['from']);
        _addChat(
          RoomChat(
            id: m['id'] ?? 'r${_chatSeq++}',
            fromId: from['id'],
            fromName: from['name'] ?? '',
            avatarUrl: from['avatar_url'],
            text: m['text'] ?? '',
          ),
        );
      case 'room.reaction':
        _reactions.add(Reaction(m['emoji'] ?? '', mine: false));
      case 'room.gift':
        final g = Map<String, dynamic>.from(m['gift']);
        final from = Map<String, dynamic>.from(m['from']);
        final to = Map<String, dynamic>.from(m['to']);
        final item = GiftItem(
          g['gift_id'],
          g['emoji'],
          (g['price'] as num).toInt(),
        );
        _reactions.add(
          Reaction(
            item.emoji,
            mine: false,
            gift: item,
            net: (g['net'] as num?)?.toInt() ?? 0,
          ),
        );
        _gifts.add(
          RoomGift(
            fromId: from['id'],
            fromName: from['name'] ?? '',
            toId: to['id'],
            toName: to['name'] ?? '',
            gift: item,
          ),
        );
      case 'room.charged':
        paidUntil = DateTime.tryParse(m['paid_until'] ?? '')?.toLocal();
        notifyListeners();
      case 'room.removed' || 'room.ended':
        exitReason = m['reason'] ?? 'host_left';
        _close();
    }
  }

  @override
  void dispose() {
    _sub.cancel();
    _links?.cancel();
    _reactions.close();
    _gifts.close();
    _approvals.close();
    _notices.close();
    _close();
    super.dispose();
  }
}

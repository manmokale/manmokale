import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'api.dart';
import 'realtime.dart';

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
}

/// Rooms: the list of live rooms, and the one I'm in. The audio goes through
/// LiveKit; the backend says who may be in which room and as what, and pushes
/// changes over the socket (room.updated, room.role, room.removed,
/// room.ended, room.charged).
class RoomsService extends ChangeNotifier {
  RoomsService(this._api, this._rt) {
    _sub = _rt.messages.listen(_onMessage);
  }
  final Api _api;
  final Realtime _rt;
  late final StreamSubscription _sub;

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

  /// Who is talking right now (user ids).
  Set<String> speaking = {};

  /// Web: the browser blocked sound until the next tap.
  bool needsTapForAudio = false;

  /// Per-minute rooms: paid up to here.
  DateTime? paidUntil;

  /// Why I'm out of the room I was in (host_left, host_ended, kicked,
  /// no_money, connection): the room screen shows it once and clears it.
  String? exitReason;

  bool get inRoom => current != null;
  bool get canSpeak => role != 'listener';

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
  Future<void> create(String title, String feeKind, int fee) async {
    final d = await _api.post('/v1/rooms', {
      'title': title,
      'fee_kind': feeKind,
      'fee': fee,
    });
    await _enter(Map<String, dynamic>.from(d));
  }

  /// Joins a room, paying what [fee] says (the fee I agreed to). Returns my
  /// balance when something was charged.
  Future<int?> join(String roomId, int fee) async {
    final d = Map<String, dynamic>.from(
      await _api.post('/v1/rooms/$roomId/join', {'fee': fee}),
    );
    await _enter(d);
    return (d['balance'] as num?)?.toInt();
  }

  Future<void> _enter(Map<String, dynamic> d) async {
    if (current != null && current!.id != d['room']['id']) await _close();
    current = RoomInfo(Map<String, dynamic>.from(d['room']));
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
        notifyListeners();
      })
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

  /// Leaves the room I'm in (the host leaving ends it).
  Future<void> leave() async {
    final id = current?.id;
    await _close();
    if (id != null) {
      try {
        await _api.post('/v1/rooms/$id/leave');
      } catch (_) {}
    }
  }

  /// Host: ends the room for everyone.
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

  /// Host: makes someone a speaker or a listener; or I step down myself.
  Future<void> setRole(String userId, String role) async {
    final id = current?.id;
    if (id != null) {
      await _api.post('/v1/rooms/$id/members/$userId/role', {'role': role});
    }
  }

  /// Host: removes someone (they can't come back).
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
    speaking = {};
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
    if (current == null || id != current!.id) return;
    switch (m['type']) {
      case 'room.updated':
        current = RoomInfo(Map<String, dynamic>.from(m['room']));
        notifyListeners();
      case 'room.role':
        role = m['role'] ?? 'listener';
        if (!canSpeak && micOn) setMic(false);
        notifyListeners();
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
    _close();
    super.dispose();
  }
}

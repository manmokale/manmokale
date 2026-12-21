import 'dart:async';

import 'package:flutter/foundation.dart';

import '../config.dart';
import 'api.dart';
import 'call_service.dart';
import 'realtime.dart';
import 'sounds.dart';

class Person {
  const Person(
    this.id,
    this.name,
    this.avatarUrl, [
    this.rate = 0,
    this.videoCalls = false,
    this.videoRate = 0,
  ]);
  final String id;
  final String name;
  final String? avatarUrl;

  /// What calling them costs per minute, in paise (0 = free).
  final int rate;

  /// They take video calls, at videoRate per minute (paise, 0 = free).
  final bool videoCalls;
  final int videoRate;

  factory Person.fromJson(Map<String, dynamic> j) => Person(
    j['id'],
    j['display_name'] ?? '',
    (j['avatar_url'] as String?)?.isEmpty == true ? null : j['avatar_url'],
    (j['rate_per_minute'] as num?)?.toInt() ?? 0,
    j['video_calls'] == true,
    (j['video_rate_per_minute'] as num?)?.toInt() ?? 0,
  );

  Peer get peer => Peer.full(
    id,
    name,
    '',
    avatarUrl,
    rate: rate,
    videoCalls: videoCalls,
    videoRate: videoRate,
  );
}

class ChatMsg {
  ChatMsg({
    required this.id,
    required this.from,
    required this.to,
    required this.body,
    required this.createdAt,
    this.readAt,
    this.pending = false,
    this.failed = false,
    this.gift,
    this.media,
    this.giftRequest,
    this.localBytes,
    this.filename,
  });
  int id;
  final String from, to, body;

  /// Set when the message is a gift: gift_id, emoji, price, net.
  final Map<String, dynamic>? gift;

  /// Set when the sender asks the other for a gift: gift_id, emoji, price,
  /// status (pending | sent | declined | cancelled), and once sent paid, net.
  Map<String, dynamic>? giftRequest;

  String? get requestStatus => giftRequest?['status'] as String?;

  /// Set when the message is a photo, video or voice note: kind
  /// (image|video|voice), url, content_type, size, duration_ms, width, height.
  /// Before it is uploaded there is no url: [localBytes] has the file.
  Map<String, dynamic>? media;
  Uint8List? localBytes;
  final String? filename;

  String? get mediaKind => media?['kind'] as String?;

  /// Where to load the media from. Paid media has a signed path on the API.
  String? get mediaUrl {
    final u = media?['url'] as String?;
    if (u == null || u.isEmpty) return null;
    return u.startsWith('/') ? AppConfig.http(u).toString() : u;
  }

  int get durationMs => (media?['duration_ms'] as num?)?.toInt() ?? 0;

  /// Paid media: what opening it costs (0 = free).
  int get price => (media?['price'] as num?)?.toInt() ?? 0;

  /// Paid media I haven't paid for: no link yet, only [preview].
  bool get locked => media?['locked'] == true;

  /// Paid media the friend has paid for (mine: they opened it).
  bool get unlocked => media?['unlocked'] == true;

  /// A tiny picture of a locked photo (data URI), shown blurred.
  String? get preview => media?['preview'] as String?;
  DateTime createdAt;
  DateTime? readAt;
  bool pending, failed;

  factory ChatMsg.fromJson(Map<String, dynamic> j) => ChatMsg(
    id: (j['id'] as num).toInt(),
    from: j['from'],
    to: j['to'],
    body: j['body'],
    createdAt: DateTime.parse(j['created_at']).toLocal(),
    readAt: j['read_at'] == null
        ? null
        : DateTime.parse(j['read_at']).toLocal(),
    gift: j['gift'] == null ? null : Map<String, dynamic>.from(j['gift']),
    media: j['media'] == null ? null : Map<String, dynamic>.from(j['media']),
    giftRequest: j['gift_request'] == null
        ? null
        : Map<String, dynamic>.from(j['gift_request']),
  );
}

class Friend {
  Friend(
    this.person, {
    this.online = false,
    this.callsOpen = false,
    this.unread = 0,
    this.last,
  });
  final Person person;
  bool online;

  /// They take calls from friends.
  bool callsOpen;
  int unread;
  ChatMsg? last;
}

/// Friends, friend requests and chats.
class FriendsService extends ChangeNotifier {
  FriendsService(this._api, this._rt) {
    _sub = _rt.messages.listen(_onMessage);
  }

  final Api _api;
  final Realtime _rt;
  late final StreamSubscription _sub;

  bool loaded = false;

  /// Friends can call me directly.
  bool callsOpen = false;
  List<Friend> friends = [];
  List<Person> incoming = [];
  List<Person> outgoing = [];

  /// Relationship with people met in calls: none | outgoing | incoming | friends.
  final Map<String, String> status = {};

  /// Loaded chat threads, oldest first.
  final Map<String, List<ChatMsg>> threads = {};
  final Set<String> _fullyLoaded = {};

  /// The friend whose chat is on screen: their new messages are read at once.
  String? openChat;

  final _events = StreamController<Map<String, dynamic>>.broadcast();

  /// friend.accepted / friend.request / friend.error, for snackbars.
  Stream<Map<String, dynamic>> get events => _events.stream;

  int get badge => friends.fold(0, (n, f) => n + f.unread) + incoming.length;

  Friend? friend(String id) {
    for (final f in friends) {
      if (f.person.id == id) return f;
    }
    return null;
  }

  Future<void> refresh() async {
    final d = Map<String, dynamic>.from(await _api.get('/v1/friends'));
    callsOpen = d['calls_open'] == true;
    friends = [
      for (final f in d['friends'] ?? const [])
        _friendFromJson(Map<String, dynamic>.from(f)),
    ];
    incoming = [
      for (final r in d['incoming'] ?? const [])
        Person.fromJson(Map<String, dynamic>.from(r['user'])),
    ];
    outgoing = [
      for (final r in d['outgoing'] ?? const [])
        Person.fromJson(Map<String, dynamic>.from(r['user'])),
    ];
    for (final f in friends) {
      status[f.person.id] = 'friends';
    }
    for (final p in incoming) {
      status[p.id] = 'incoming';
    }
    for (final p in outgoing) {
      status[p.id] = 'outgoing';
    }
    loaded = true;
    notifyListeners();
  }

  Friend _friendFromJson(Map<String, dynamic> j) => Friend(
    Person.fromJson(j),
    online: j['online'] == true,
    callsOpen: j['calls_open'] == true,
    unread: (j['unread'] as num?)?.toInt() ?? 0,
    last: j['last_message'] == null
        ? null
        : ChatMsg.fromJson(Map<String, dynamic>.from(j['last_message'])),
  );

  /// Lets friends call me directly (or stops it).
  Future<void> setCallsOpen(bool open) async {
    final before = callsOpen;
    callsOpen = open;
    notifyListeners();
    try {
      await _api.put('/v1/friends/calls', {'open': open});
    } catch (_) {
      callsOpen = before;
      notifyListeners();
      rethrow;
    }
  }

  // ---- friend requests

  Future<void> fetchStatus(String userId) async {
    try {
      final d = await _api.get('/v1/friends/$userId');
      status[userId] = d['status'];
      notifyListeners();
    } catch (_) {}
  }

  /// "Add friend" during a call; accepting an incoming request is the same.
  void requestInCall(String callId, String peerId) {
    _rt.send({'type': 'friend.request', 'call_id': callId});
    if (status[peerId] != 'incoming') {
      status[peerId] = 'outgoing';
      notifyListeners();
    }
  }

  /// "Add friend" on a public profile; accepts if they already asked me.
  Future<void> request(String userId) async {
    final d = await _api.post('/v1/friends/$userId');
    status[userId] = d['status'];
    notifyListeners();
    await refresh();
  }

  Future<void> accept(String userId) async {
    final d = await _api.post('/v1/friends/$userId/accept');
    status[userId] = d['status'];
    await refresh();
  }

  /// Decline a request, withdraw mine, or unfriend.
  Future<void> remove(String userId) async {
    await _api.delete('/v1/friends/$userId');
    status[userId] = 'none';
    threads.remove(userId);
    _fullyLoaded.remove(userId);
    await refresh();
  }

  // ---- chat

  bool hasMore(String friendId) => !_fullyLoaded.contains(friendId);

  /// Loads the latest page, or the page before the oldest loaded message.
  Future<void> loadMessages(String friendId, {bool older = false}) async {
    final t = threads[friendId];
    final before = older && t != null && t.isNotEmpty ? t.first.id : 0;
    final d = await _api.get(
      '/v1/chats/$friendId/messages?limit=40${before > 0 ? '&before=$before' : ''}',
    );
    final page = [
      for (final m in (d['messages'] as List).reversed)
        ChatMsg.fromJson(Map<String, dynamic>.from(m)),
    ];
    if (page.length < 40) _fullyLoaded.add(friendId);
    if (older && t != null) {
      threads[friendId] = [...page, ...t];
    } else {
      // Keep any unsent messages at the end.
      final unsent = (t ?? []).where((m) => m.pending || m.failed);
      threads[friendId] = [...page, ...unsent];
    }
    notifyListeners();
  }

  Future<void> send(String friendId, String body, {required String me}) async {
    final local = ChatMsg(
      id: -DateTime.now().microsecondsSinceEpoch,
      from: me,
      to: friendId,
      body: body,
      createdAt: DateTime.now(),
      pending: true,
    );
    (threads[friendId] ??= []).add(local);
    notifyListeners();
    await _deliver(friendId, local);
  }

  /// Sends a photo, video or voice note. It shows at once from [bytes] and
  /// is uploaded behind it; a failed upload can be retried like a message.
  Future<void> sendMedia(
    String friendId, {
    required String me,
    required String kind,
    required Uint8List bytes,
    required String filename,
    int durationMs = 0,
    int width = 0,
    int height = 0,
    int price = 0,
  }) async {
    final local = ChatMsg(
      id: -DateTime.now().microsecondsSinceEpoch,
      from: me,
      to: friendId,
      body: '',
      createdAt: DateTime.now(),
      pending: true,
      media: {
        'kind': kind,
        'size': bytes.length,
        if (durationMs > 0) 'duration_ms': durationMs,
        if (width > 0) 'width': width,
        if (height > 0) 'height': height,
        if (price > 0) 'price': price,
      },
      localBytes: bytes,
      filename: filename,
    );
    (threads[friendId] ??= []).add(local);
    notifyListeners();
    await _deliver(friendId, local);
  }

  /// Sends a gift in chat: paid now, and they get it at once.
  Future<void> sendGift(String friendId, String giftId) async {
    final d = await _api.post('/v1/chats/$friendId/gifts', {'gift_id': giftId});
    final msg = ChatMsg.fromJson(Map<String, dynamic>.from(d['message']));
    final t = threads[friendId] ??= [];
    if (!t.any((x) => x.id == msg.id)) t.add(msg);
    final f = friend(friendId);
    if (f != null) {
      f.last = msg;
      _sortFriends();
    }
    notifyListeners();
  }

  /// Asks a friend in chat for a gift: they pay, I get it.
  Future<void> requestGift(String friendId, String giftId) async {
    final d = await _api.post('/v1/chats/$friendId/gift-requests', {
      'gift_id': giftId,
    });
    _addMine(friendId, ChatMsg.fromJson(Map<String, dynamic>.from(d)));
  }

  /// Answers a gift request: send (I pay for what they asked), decline, or
  /// cancel (my own). Returns my balance after sending, else null.
  Future<int?> answerGiftRequest(
    String friendId,
    ChatMsg m,
    String action,
  ) async {
    final d = await _api.post(
      '/v1/chats/$friendId/gift-requests/${m.id}/$action',
    );
    _updated(ChatMsg.fromJson(Map<String, dynamic>.from(d['message'])));
    return (d['balance'] as num?)?.toInt();
  }

  void _addMine(String friendId, ChatMsg msg) {
    final t = threads[friendId] ??= [];
    if (!t.any((x) => x.id == msg.id)) t.add(msg);
    final f = friend(friendId);
    if (f != null) {
      f.last = msg;
      _sortFriends();
    }
    notifyListeners();
  }

  /// A gift request changed (sent, declined, cancelled): update it in place.
  void _updated(ChatMsg msg) {
    final who = threads.containsKey(msg.from) ? msg.from : msg.to;
    for (final x in threads[who] ?? const <ChatMsg>[]) {
      if (x.id == msg.id) x.giftRequest = msg.giftRequest;
    }
    final f = friend(who);
    if (f != null && f.last?.id == msg.id) {
      f.last!.giftRequest = msg.giftRequest;
    }
    notifyListeners();
  }

  Future<void> retry(String friendId, ChatMsg m) async {
    m.failed = false;
    m.pending = true;
    notifyListeners();
    await _deliver(friendId, m);
  }

  Future<void> _deliver(String friendId, ChatMsg local) async {
    try {
      final saved = ChatMsg.fromJson(
        Map<String, dynamic>.from(
          local.media == null
              ? await _api.post('/v1/chats/$friendId/messages', {
                  'body': local.body,
                })
              : await _uploadMedia(friendId, local),
        ),
      );
      local
        ..id = saved.id
        ..createdAt = saved.createdAt
        ..media = saved.media ?? local.media
        ..pending = false;
      // Uploaded: the bubble shows the stored copy from now on.
      if (saved.mediaUrl != null) local.localBytes = null;
      final f = friend(friendId);
      if (f != null) {
        f.last = local;
        _sortFriends();
      }
    } catch (e) {
      local
        ..pending = false
        ..failed = true;
      _events.add({'type': 'chat.error', 'error': e});
    }
    notifyListeners();
  }

  Future<dynamic> _uploadMedia(String friendId, ChatMsg m) {
    final media = m.media!;
    return _api.upload(
      '/v1/chats/$friendId/media',
      m.localBytes!,
      m.filename ?? 'file',
      fields: {
        'kind': '${media['kind']}',
        for (final k in const ['duration_ms', 'width', 'height', 'price'])
          if (media[k] != null) k: '${media[k]}',
      },
      // A video on a slow connection: give it time.
      timeout: Duration(seconds: m.mediaKind == 'video' ? 600 : 120),
    );
  }

  /// Pays to open their paid media. Returns my balance after paying (null
  /// if it was already paid for). Throws `insufficient_balance` and the like.
  Future<int?> unlockMedia(String friendId, ChatMsg m) async {
    final d = Map<String, dynamic>.from(
      await _api.post('/v1/chats/$friendId/media/${m.id}/unlock'),
    );
    final opened = ChatMsg.fromJson(Map<String, dynamic>.from(d['message']));
    m.media = opened.media;
    notifyListeners();
    return (d['balance'] as num?)?.toInt();
  }

  Future<void> markRead(String friendId) async {
    final f = friend(friendId);
    if (f != null && f.unread > 0) {
      f.unread = 0;
      notifyListeners();
    }
    try {
      await _api.post('/v1/chats/$friendId/read');
    } catch (_) {}
  }

  void _sortFriends() {
    DateTime at(Friend f) => f.last?.createdAt ?? DateTime(2000);
    friends.sort((a, b) => at(b).compareTo(at(a)));
  }

  void _onMessage(Map<String, dynamic> m) {
    switch (m['type']) {
      case 'friend.calls':
        final f = friend(m['user_id'] ?? '');
        if (f != null) {
          f.callsOpen = m['open'] == true;
          // They just changed it, so they're online.
          f.online = true;
          notifyListeners();
        }
      case 'friend.status':
        status[m['user_id']] = m['status'];
        notifyListeners();
        if (m['status'] == 'friends') refresh().catchError((_) {});
      case 'friend.request':
        final p = Person.fromJson(Map<String, dynamic>.from(m['from']));
        status[p.id] = 'incoming';
        if (!incoming.any((x) => x.id == p.id)) {
          incoming.insert(0, p);
          Sounds.chime();
        }
        notifyListeners();
        _events.add(m);
      case 'friend.accepted':
        final p = Person.fromJson(Map<String, dynamic>.from(m['friend']));
        status[p.id] = 'friends';
        notifyListeners();
        _events.add(m);
        refresh().catchError((_) {});
      case 'friend.removed':
        status[m['user_id']] = 'none';
        threads.remove(m['user_id']);
        refresh().catchError((_) {});
      case 'friend.error':
        _events.add(m);
      case 'chat.message':
        final msg = ChatMsg.fromJson(Map<String, dynamic>.from(m['message']));
        final t = threads[msg.from];
        if (t != null && !t.any((x) => x.id == msg.id)) t.add(msg);
        final f = friend(msg.from);
        if (f != null) {
          f.last = msg;
          if (openChat == msg.from) {
            markRead(msg.from);
          } else {
            f.unread++;
            Sounds.chime();
          }
          _sortFriends();
        } else {
          refresh().catchError((_) {});
        }
        notifyListeners();
      case 'chat.media_unlocked':
        // A friend paid to open my media: mark it, and say what I earned.
        final id = (m['message_id'] as num).toInt();
        for (final x in threads[m['user_id']] ?? const <ChatMsg>[]) {
          if (x.id == id && x.media != null) x.media!['unlocked'] = true;
        }
        Sounds.chime();
        notifyListeners();
        _events.add(m);
      case 'chat.updated':
        final msg = ChatMsg.fromJson(Map<String, dynamic>.from(m['message']));
        _updated(msg);
        // They sent the gift I asked for: it's mine now.
        if (msg.requestStatus == 'sent') Sounds.chime();
      case 'chat.read':
        final upto = (m['upto'] as num).toInt();
        for (final x in threads[m['user_id']] ?? const <ChatMsg>[]) {
          if (x.id > 0 && x.id <= upto && x.to == m['user_id']) {
            x.readAt ??= DateTime.now();
          }
        }
        notifyListeners();
    }
  }

  @override
  void dispose() {
    _sub.cancel();
    _events.close();
    super.dispose();
  }
}

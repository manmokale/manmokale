import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

import '../config.dart';
import 'api.dart';
import 'places.dart';

/// One photo story. [seen] is for the viewer; [views] only on my own.
class StoryItem {
  StoryItem(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'];

  /// Where to load the photo; empty while a paid story is locked. A paid
  /// story's link is a signed path on the API.
  String get url {
    final u = json['url'] as String? ?? '';
    return u.startsWith('/') ? AppConfig.http(u).toString() : u;
  }

  /// What opening it costs (0 = free).
  int get price => (json['price'] as num?)?.toInt() ?? 0;

  /// A paid story I haven't paid for: no link, only [preview].
  bool get locked => json['locked'] == true;

  /// The tiny blurred hint (data URI) of a locked story.
  String? get preview => json['preview'] as String?;

  /// Only on my own paid stories: how many paid, and what I earned.
  int? get buyers => (json['buyers'] as num?)?.toInt();
  int? get earned => (json['earned'] as num?)?.toInt();

  /// Takes the server's fresh copy (after paying for it).
  void replaceWith(StoryItem s) => json
    ..clear()
    ..addAll(s.json);
  DateTime get createdAt => DateTime.parse(json['created_at']).toLocal();
  bool get seen => json['seen'] == true;
  set seen(bool v) => json['seen'] = v;
  int? get views => (json['views'] as num?)?.toInt();
}

/// A profile someone can open: public, or a friend's.
class ProfileView {
  ProfileView(this.json, this.stories, {this.friendStatus = 'none'});
  final Map<String, dynamic> json;
  final List<StoryItem> stories;

  /// none | outgoing | incoming | friends.
  final String friendStatus;
  String get id => json['id'];
  String get name => json['display_name'] ?? '';
  String get gender => json['gender'] ?? '';
  int get age => (json['age'] as num?)?.toInt() ?? 0;
  String? get avatarUrl => json['avatar_url'];
  List<String> get languages =>
      List<String>.from(json['languages'] ?? const []);
  List<String> get topics => List<String>.from(json['topics'] ?? const []);
  Place? get city => Place.fromJson(json['city']);
  String get bio => json['bio'] ?? '';
  int get rate => (json['rate_per_minute'] as num?)?.toInt() ?? 0;
  bool get online => json['online'] == true;
  bool get available => json['available'] == true;
  bool get friend => json['friend'] == true;
  bool get videoCalls => json['video_calls'] == true;
  int get videoRate => (json['video_rate_per_minute'] as num?)?.toInt() ?? 0;
}

/// Stories and profiles on the server.
class StoriesApi {
  StoriesApi(this._api);
  final Api _api;

  List<StoryItem> _list(dynamic d) => [
    for (final s in d['stories'] ?? const [])
      StoryItem(Map<String, dynamic>.from(s)),
  ];

  /// Throws ApiException `profile_private` when it isn't mine to see.
  Future<ProfileView> profile(String userId) async {
    final d = await _api.get('/v1/users/$userId/profile');
    return ProfileView(
      Map<String, dynamic>.from(d['profile']),
      _list(d),
      friendStatus: d['friend_status'] ?? 'none',
    );
  }

  Future<List<StoryItem>> mine() async =>
      _list(await _api.get('/v1/me/stories'));

  /// Picks a photo (big enough to crop and zoom); null if nothing was picked.
  Future<Uint8List?> pick(ImageSource source) async {
    final file = await ImagePicker().pickImage(
      source: source,
      maxWidth: 2160,
      maxHeight: 2160,
      imageQuality: 90,
    );
    return file?.readAsBytes();
  }

  /// Posts a cropped story photo (JPEG); price 0 = free to view.
  Future<StoryItem> post(Uint8List bytes, {int price = 0}) async {
    final d = await _api.upload(
      '/v1/me/stories',
      bytes,
      'story.jpg',
      fields: {if (price > 0) 'price': '$price'},
    );
    return StoryItem(Map<String, dynamic>.from(d));
  }

  /// Pays to open a paid story. Returns it opened, and my balance after
  /// paying (null when it was already paid for).
  Future<(StoryItem, int?)> unlock(String id) async {
    final d = await _api.post('/v1/stories/$id/unlock');
    return (
      StoryItem(Map<String, dynamic>.from(d['story'])),
      (d['balance'] as num?)?.toInt(),
    );
  }

  Future<void> delete(String id) => _api.delete('/v1/me/stories/$id');

  /// Best effort: the unseen ring and the owner's view count.
  Future<void> markSeen(String id) async {
    try {
      await _api.post('/v1/stories/$id/seen');
    } catch (_) {}
  }
}

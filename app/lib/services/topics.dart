import 'package:material_ui/material_ui.dart';

import 'api.dart';

/// One topic people can pick; its name is the strings key `topic_<id>`.
class Topic {
  const Topic(this.id, this.emoji);
  final String id;
  final String emoji;
}

/// The topics on offer and how many one person may pick (GET /v1/topics).
class TopicCatalog {
  const TopicCatalog({this.max = 5, this.list = const []});
  final int max;
  final List<Topic> list;

  Topic? byId(String id) {
    for (final t in list) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// ids that are still on offer, in the given order.
  List<Topic> known(Iterable<String> ids) => [for (final id in ids) ?byId(id)];
}

/// The topic list, loaded once at start. A plain notifier so any widget can
/// follow it without a provider.
class Topics {
  Topics._();

  static final catalog = ValueNotifier<TopicCatalog>(const TopicCatalog());

  static Future<void> load(Api api) async {
    try {
      final d = await api.get('/v1/topics');
      catalog.value = TopicCatalog(
        max: (d['max'] as num?)?.toInt() ?? 5,
        list: [
          for (final t in d['topics'] ?? const [])
            Topic(t['id'] as String, t['emoji'] as String? ?? ''),
        ],
      );
    } catch (e) {
      debugPrint('topics: $e');
    }
  }
}

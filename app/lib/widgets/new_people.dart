import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/person_screen.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/topics.dart';
import 'edge_fade.dart';
import 'people_section.dart' show PublicPerson;
import 'recent_calls.dart' show PersonBubble, timeAgo;
import 'topics.dart';

/// Public profiles that joined lately, as a row of avatars on Home. Tapping
/// one opens their profile. Hidden when there is no one new.
///
/// With [suggested], the people who share my topics instead, each with how
/// many topics we share; it reloads when my topics change.
class NewPeopleRow extends StatefulWidget {
  const NewPeopleRow({super.key, this.suggested = false});
  final bool suggested;

  @override
  State<NewPeopleRow> createState() => NewPeopleRowState();
}

class NewPeopleRowState extends State<NewPeopleRow> {
  List<PublicPerson> _people = [];
  String? _topicsSeen;

  @override
  void initState() {
    super.initState();
    reload();
  }

  /// Re-reads the list (also on Home's pull to refresh).
  Future<void> reload() async {
    try {
      final d = await context.read<Session>().api.get(
        widget.suggested ? '/v1/people/suggested' : '/v1/people/new',
      );
      if (!mounted) return;
      setState(() {
        _people = [
          for (final p in d['people'] ?? const [])
            PublicPerson(Map<String, dynamic>.from(p)),
        ];
      });
    } catch (_) {
      // Keep what we have; the row stays hidden until it loads.
    }
  }

  Future<void> _open(PublicPerson p) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonScreen(userId: p.id, name: p.name),
      ),
    );
    reload();
  }

  @override
  Widget build(BuildContext context) {
    final mine = context.watch<Session>().me?.topics ?? const <String>[];
    if (widget.suggested) {
      final key = mine.join(',');
      if (_topicsSeen != null && key != _topicsSeen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) reload();
        });
      }
      _topicsSeen = key;
    }
    if (_people.isEmpty) return const SizedBox.shrink();
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The same heading as "Talk to someone" below.
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 36, 4, 14),
          child: Text(
            i18n.t(widget.suggested ? 'suggested_people' : 'new_people'),
            style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        FadingRow(
          children: [
            for (final p in _people)
              PersonBubble(
                person: p,
                subtitle: widget.suggested
                    ? _shared(i18n, mine, p.topics)
                    : (p.joinedAt == null ? '' : timeAgo(i18n, p.joinedAt!)),
                onTap: () => _open(p),
              ),
          ],
        ),
      ],
    );
  }
}

/// The topics we share: one shows its emoji and name, more show a count.
String _shared(I18n i18n, List<String> mine, List<String> theirs) {
  final shared = Topics.catalog.value.known(theirs.where(mine.contains));
  if (shared.isEmpty) return '';
  if (shared.length == 1) return topicLabel(i18n, shared.first);
  return i18n.t('common_topics', {'n': shared.length});
}

/// "Suggested for you" on Home, or a nudge to pick topics when I have none.
class SuggestedPeople extends StatelessWidget {
  const SuggestedPeople({super.key, required this.rowKey});
  final GlobalKey<NewPeopleRowState> rowKey;

  @override
  Widget build(BuildContext context) {
    final mine = context.watch<Session>().me?.topics ?? const <String>[];
    if (mine.isEmpty) return const TopicsPrompt();
    return NewPeopleRow(key: rowKey, suggested: true);
  }
}

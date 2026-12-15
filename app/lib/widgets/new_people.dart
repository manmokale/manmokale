import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/person_screen.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import 'edge_fade.dart';
import 'people_section.dart' show PublicPerson;
import 'recent_calls.dart' show PersonBubble, timeAgo;

/// Public profiles that joined lately, as a row of avatars on Home. Tapping
/// one opens their profile. Hidden when there is no one new.
class NewPeopleRow extends StatefulWidget {
  const NewPeopleRow({super.key});

  @override
  State<NewPeopleRow> createState() => NewPeopleRowState();
}

class NewPeopleRowState extends State<NewPeopleRow> {
  List<PublicPerson> _people = [];

  @override
  void initState() {
    super.initState();
    reload();
  }

  /// Re-reads the list (also on Home's pull to refresh).
  Future<void> reload() async {
    try {
      final d = await context.read<Session>().api.get('/v1/people/new');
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
            i18n.t('new_people'),
            style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        FadingRow(
          children: [
            for (final p in _people)
              PersonBubble(
                person: p,
                subtitle: p.joinedAt == null ? '' : timeAgo(i18n, p.joinedAt!),
                onTap: () => _open(p),
              ),
          ],
        ),
      ],
    );
  }
}

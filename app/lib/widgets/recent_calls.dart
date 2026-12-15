import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/call_screen.dart' show formatDuration;
import '../screens/person_screen.dart';
import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import 'fancy.dart';
import 'people_section.dart' show PublicPerson, presenceColor;
import 'shimmer.dart';

/// One person I talked to lately.
class RecentCall {
  RecentCall(Map<String, dynamic> j)
    : person = PublicPerson(Map<String, dynamic>.from(j['person'])),
      at = DateTime.parse(j['at']).toLocal(),
      seconds = (j['seconds'] as num?)?.toInt() ?? 0,
      canView = j['can_view'] == true;
  final PublicPerson person;
  final DateTime at;
  final int seconds;
  final bool canView;
}

/// The people I talked to lately, as a row of avatars on Home. Tapping one
/// opens their profile, or says it is private. Hidden until the first call.
class RecentCallsRow extends StatefulWidget {
  const RecentCallsRow({super.key});

  @override
  State<RecentCallsRow> createState() => RecentCallsRowState();
}

class RecentCallsRowState extends State<RecentCallsRow> {
  List<RecentCall> _calls = [];
  bool _loaded = false; // the first answer came (shimmer until then)
  bool _wasBusy = false;

  @override
  void initState() {
    super.initState();
    reload();
  }

  /// Re-reads the list (also on Home's pull to refresh).
  Future<void> reload() async {
    try {
      final d = await context.read<Session>().api.get('/v1/me/recent-calls');
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _calls = [
          for (final c in d['calls'] ?? const [])
            RecentCall(Map<String, dynamic>.from(c)),
        ];
      });
    } catch (_) {
      // Keep what we have.
      if (mounted && !_loaded) setState(() => _loaded = true);
    }
  }

  String _ago(I18n i18n, DateTime at) => timeAgo(i18n, at);

  Future<void> _open(RecentCall c) async {
    if (c.canView) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              PersonScreen(userId: c.person.id, name: c.person.name),
        ),
      );
      reload();
      return;
    }
    final i18n = context.read<I18n>();
    final text = Theme.of(context).textTheme;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GradientAvatar(
                name: c.person.name,
                size: 84,
                imageUrl: c.person.avatarUrl,
              ),
              const SizedBox(height: 12),
              Text(
                c.person.name,
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                i18n.t('recent_talked', {
                  'time': formatDuration(c.seconds),
                  'ago': _ago(i18n, c.at),
                }),
                style: text.bodyMedium?.copyWith(color: AppColors.muted),
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.lock_outline_rounded,
                    size: 18,
                    color: AppColors.muted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      i18n.t('recent_private', {'name': c.person.name}),
                      style: text.bodyMedium,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    // A call just ended: it belongs at the front of the row.
    final busy = context.select<CallService, bool>((c) => c.busy);
    if (_wasBusy && !busy) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) reload();
      });
    }
    _wasBusy = busy;
    if (!_loaded) {
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionLabel(i18n.t('recent_calls'), big: true),
            SizedBox(
              height: 92,
              child: Shimmer(
                // Five placeholders are wider than a narrow phone: let them
                // run off the edge instead of overflowing.
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const NeverScrollableScrollPhysics(),
                  child: Row(
                    children: [
                      for (var i = 0; i < 5; i++)
                        const Padding(
                          padding: EdgeInsets.only(right: 14),
                          child: SizedBox(
                            width: 64,
                            child: Column(
                              children: [
                                Bone.circle(58),
                                SizedBox(height: 8),
                                Bone(width: 40, height: 10),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (_calls.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionLabel(i18n.t('recent_calls'), big: true),
          // Sized by its items, not a fixed height: larger system font
          // sizes make the name and time taller.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 14,
              children: [for (final c in _calls) _item(context, i18n, text, c)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(BuildContext context, I18n i18n, TextTheme text, RecentCall c) =>
      PersonBubble(
        person: c.person,
        subtitle: _ago(i18n, c.at),
        onTap: () => _open(c),
      );
}

/// "just now", "5 min ago", "3 h ago", "2 days ago".
String timeAgo(I18n i18n, DateTime at) {
  final d = DateTime.now().difference(at);
  if (d.inMinutes < 1) return i18n.t('just_now');
  if (d.inHours < 1) return i18n.t('minutes_ago', {'n': '${d.inMinutes}'});
  if (d.inDays < 1) return i18n.t('hours_ago', {'n': '${d.inHours}'});
  return i18n.t('days_ago', {'n': '${d.inDays}'});
}

/// A person in a row of avatars on Home: photo with their presence dot, first
/// name and a short line under it.
class PersonBubble extends StatelessWidget {
  const PersonBubble({
    super.key,
    required this.person,
    required this.subtitle,
    required this.onTap,
  });
  final PublicPerson person;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: SizedBox(
        width: 64,
        child: Column(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                GradientAvatar(
                  name: person.name,
                  size: 58,
                  imageUrl: person.avatarUrl,
                ),
                Positioned(
                  right: 2,
                  bottom: 2,
                  child: Container(
                    width: 13,
                    height: 13,
                    decoration: BoxDecoration(
                      color: presenceColor(
                        available: person.available,
                        online: person.online,
                      ),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              person.name.split(' ').first,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.labelMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.labelSmall?.copyWith(color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

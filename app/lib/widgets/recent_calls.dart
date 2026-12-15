import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/call_screen.dart' show formatDuration;
import '../screens/person_screen.dart';
import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import 'fancy.dart';
import 'people_section.dart' show PublicPerson;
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

  String _ago(I18n i18n, DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return i18n.t('just_now');
    if (d.inHours < 1) return i18n.t('minutes_ago', {'n': '${d.inMinutes}'});
    if (d.inDays < 1) return i18n.t('hours_ago', {'n': '${d.inHours}'});
    return i18n.t('days_ago', {'n': '${d.inDays}'});
  }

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
            SectionLabel(i18n.t('recent_calls')),
            SizedBox(
              height: 92,
              child: Shimmer(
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
          SectionLabel(i18n.t('recent_calls')),
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _calls.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (context, i) {
                final c = _calls[i];
                final first = c.person.name.split(' ').first;
                return InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => _open(c),
                  child: SizedBox(
                    width: 64,
                    child: Column(
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            GradientAvatar(
                              name: c.person.name,
                              size: 58,
                              imageUrl: c.person.avatarUrl,
                            ),
                            if (c.person.online)
                              Positioned(
                                right: 2,
                                bottom: 2,
                                child: Container(
                                  width: 13,
                                  height: 13,
                                  decoration: BoxDecoration(
                                    color: AppColors.mint,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          first,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          _ago(i18n, c.at),
                          style: text.labelSmall?.copyWith(
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

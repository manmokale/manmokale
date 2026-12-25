import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';

/// Today's numbers at a glance; refreshes every 20 seconds.
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key, required this.api, required this.go});
  final Api api;

  /// Opens another page (index into the shell's pages).
  final ValueChanged<int> go;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final _loader = GlobalKey<LoaderState<Map<String, dynamic>>>();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _loader.currentState?.reload(),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<Map<String, dynamic>> _load() async =>
      Map<String, dynamic>.from(await widget.api.get('/v1/admin/stats'));

  @override
  Widget build(BuildContext context) {
    return Loader<Map<String, dynamic>>(
      key: _loader,
      load: _load,
      build: (context, s, reload) {
        num n(String k) => (s[k] as num?) ?? 0;
        num p(String k, String period) =>
            ((s[k] as Map?)?[period] as num?) ?? 0;
        Widget section(String title, List<Widget> cards) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 20, 4, 10),
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            Wrap(spacing: 12, runSpacing: 12, children: cards),
          ],
        );
        return ListView(
          padding: const EdgeInsets.all(24),
          children: [
            PageHeader(
              'Dashboard',
              trailing: IconButton(
                tooltip: 'Refresh',
                onPressed: reload,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ),
            section('Right now', [
              _Stat('Online', '${n('online')}', Icons.wifi_rounded, C.green),
              _Stat(
                'In calls',
                '${n('in_calls')}',
                Icons.call_rounded,
                C.violet,
              ),
              _Stat(
                'Searching',
                '${n('searching')}',
                Icons.search_rounded,
                C.amber,
              ),
              _Stat(
                'Live rooms',
                '${n('live_rooms')}',
                Icons.podcasts_rounded,
                C.rose,
                sub: '${n('in_rooms')} people in them',
                onTap: () => widget.go(4),
              ),
            ]),
            section('Needs attention', [
              _Stat(
                'Open reports',
                '${n('open_reports')}',
                Icons.flag_rounded,
                C.red,
                onTap: () => widget.go(2),
              ),
              _Stat(
                'Payouts to pay',
                '${n('payouts_pending')}',
                Icons.payments_rounded,
                C.amber,
                sub: rupees(n('payouts_pending_n')),
                onTap: () => widget.go(3),
              ),
              _Stat(
                'Suspended or banned',
                '${n('suspended')}',
                Icons.block_rounded,
                C.muted,
              ),
            ]),
            for (final (label, period) in [
              ('Last 24 hours', '24h'),
              ('Last 7 days', '7d'),
              ('Last 30 days', '30d'),
            ])
              section(label, [
                _Stat(
                  'Sign-ups',
                  '${p('signups', period)}',
                  Icons.person_add_rounded,
                  C.violet,
                ),
                _Stat(
                  'Coins bought',
                  rupees(p('topups', period)),
                  Icons.account_balance_wallet_rounded,
                  C.green,
                ),
                _Stat(
                  'Revenue (our cut)',
                  rupees(p('revenue', period)),
                  Icons.trending_up_rounded,
                  C.rose,
                ),
              ]),
            section('All time', [
              _Stat('Users', '${n('users')}', Icons.people_rounded, C.violet),
            ]),
          ],
        );
      },
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(
    this.label,
    this.value,
    this.icon,
    this.color, {
    this.sub,
    this.onTap,
  });
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final String? sub;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SizedBox(
      width: 230,
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 18, color: color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        label,
                        style: text.labelLarge?.copyWith(color: C.muted),
                      ),
                    ),
                    if (onTap != null)
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: C.muted,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  value,
                  style: text.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: C.ink,
                  ),
                ),
                if (sub != null) ...[
                  const SizedBox(height: 2),
                  Text(sub!, style: text.bodySmall?.copyWith(color: C.muted)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

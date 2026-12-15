import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import 'call_screen.dart';
import '../widgets/shimmer.dart';

/// Talk totals, progress towards earning (for earner genders), wallet when billing is on.
class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  late Future<Map<String, dynamic>> _future;

  @override
  void initState() {
    super.initState();
    _future = context.read<Session>().stats();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: Text(i18n.t('stats_title'))),
      body: AuroraBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: FutureBuilder<Map<String, dynamic>>(
                future: _future,
                builder: (context, snap) {
                  if (snap.hasError) {
                    return Center(child: Text(i18n.error(snap.error!)));
                  }
                  if (!snap.hasData) {
                    return const SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(20, 0, 20, 32),
                      child: BoneStats(),
                    );
                  }
                  final d = snap.data!;
                  final s = d['stats'] as Map<String, dynamic>;
                  final earner = d['earner'] as Map<String, dynamic>?;
                  final wallet = d['wallet'] as Map<String, dynamic>;
                  final total = (s['total_seconds'] as num).toInt();
                  return RefreshIndicator(
                    onRefresh: () {
                      final f = context.read<Session>().stats();
                      setState(() => _future = f);
                      return f;
                    },
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                      children: [
                        _BigStat(
                          label: i18n.t('total_talk'),
                          value: formatDuration(total),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: StatTile(
                                icon: Icons.call_rounded,
                                label: i18n.t('calls_count'),
                                value: '${s['calls_count']}',
                                colors: AppColors.forName('a'),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: StatTile(
                                icon: Icons.star_rounded,
                                label: i18n.t('long_calls'),
                                value: '${s['long_calls_count']}',
                                colors: AppColors.forName('b'),
                              ),
                            ),
                          ],
                        ),
                        if (wallet['enabled'] == true) ...[
                          const SizedBox(height: 14),
                          StatTile(
                            icon: Icons.account_balance_wallet_rounded,
                            label: i18n.t('wallet_balance'),
                            value:
                                '${wallet['currency']} ${((wallet['balance'] as num) / 100).toStringAsFixed(2)}',
                            colors: AppColors.forName('c'),
                          ),
                        ],
                        if (earner != null) ...[
                          const SizedBox(height: 14),
                          EarnerCard(i18n: i18n, stats: s, earner: earner),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BigStat extends StatelessWidget {
  const _BigStat({required this.label, required this.value});
  final String label, value;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: AppColors.brand,
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: AppColors.violet.withValues(alpha: 0.3),
            blurRadius: 30,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: text.titleSmall?.copyWith(color: Colors.white70),
                ),
                const SizedBox(height: 6),
                Text(
                  value,
                  style: text.displaySmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.graphic_eq_rounded, color: Colors.white54, size: 56),
        ],
      ),
    );
  }
}

class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.colors,
  });
  final IconData icon;
  final String label, value;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return GlassCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: colors),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 14),
          Text(
            value,
            style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          Text(
            label,
            style: text.bodySmall?.copyWith(color: AppColors.muted),
            maxLines: 2,
          ),
        ],
      ),
    );
  }
}

class EarnerCard extends StatelessWidget {
  const EarnerCard({
    super.key,
    required this.i18n,
    required this.stats,
    required this.earner,
  });
  final I18n i18n;
  final Map<String, dynamic> stats, earner;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final needSec = (earner['required_total_seconds'] as num).toInt();
    final needLong = (earner['required_long_calls'] as num).toInt();
    final haveSec = (stats['total_seconds'] as num).toInt();
    final haveLong = (stats['long_calls_count'] as num).toInt();
    final eligible = earner['eligible'] == true;
    final progress = eligible
        ? 1.0
        : (needSec == 0 ? 1.0 : (haveSec / needSec).clamp(0.0, 1.0));

    return GlassCard(
      child: Row(
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: progress),
            duration: const Duration(milliseconds: 1200),
            curve: Curves.easeOutCubic,
            builder: (context, v, _) => SizedBox(
              width: 108,
              height: 108,
              child: CustomPaint(
                painter: _RingPainter(v),
                child: Center(
                  child: eligible
                      ? const Icon(
                          Icons.workspace_premium_rounded,
                          color: AppColors.rose,
                          size: 44,
                        )
                      : Text(
                          '${(v * 100).round()}%',
                          style: text.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  eligible
                      ? i18n.t('earner_eligible')
                      : i18n.t('earner_progress', {'hours': needSec ~/ 3600}),
                  style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (!eligible) ...[
                  const SizedBox(height: 10),
                  _Check(
                    done: haveSec >= needSec,
                    label:
                        '${formatDuration(haveSec)} / ${formatDuration(needSec)}',
                  ),
                  const SizedBox(height: 4),
                  _Check(
                    done: haveLong >= needLong,
                    label: '${i18n.t('long_calls')}: $haveLong / $needLong',
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check({required this.done, required this.label});
  final bool done;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(
        done
            ? Icons.check_circle_rounded
            : Icons.radio_button_unchecked_rounded,
        size: 18,
        color: done ? AppColors.mint : AppColors.muted,
      ),
      const SizedBox(width: 6),
      Expanded(
        child: Text(label, style: Theme.of(context).textTheme.bodySmall),
      ),
    ],
  );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value);
  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final stroke = size.width * 0.1;
    final r = rect.deflate(stroke / 2);
    canvas.drawArc(
      r,
      0,
      2 * math.pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = AppColors.violet.withValues(alpha: 0.1),
    );
    canvas.drawArc(
      r,
      -math.pi / 2,
      2 * math.pi * value,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..shader = const SweepGradient(
          colors: [AppColors.rose, AppColors.violet, AppColors.rose],
          transform: GradientRotation(-math.pi / 2),
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.value != value;
}

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/shimmer.dart';
import '../widgets/top_bar.dart' show Frame, kColumnWidth;
import 'call_screen.dart' show formatDuration;

/// My talk stats and earnings (gifts, paid talk, progress towards earning).
/// Opened from the wallet; refreshed after every call and by pulling down.
class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  late Future<Map<String, dynamic>> _stats;
  late final CallService _calls;
  CallPhase _lastPhase = CallPhase.idle;

  @override
  void initState() {
    super.initState();
    _stats = context.read<Session>().stats();
    // New totals after every call.
    _calls = context.read<CallService>()..addListener(_onCall);
    _lastPhase = _calls.phase;
  }

  @override
  void dispose() {
    _calls.removeListener(_onCall);
    super.dispose();
  }

  void _reload() {
    final stats = context.read<Session>().stats();
    setState(() {
      _stats = stats;
    });
  }

  void _onCall() {
    final p = _calls.phase;
    if (p == CallPhase.ended && _lastPhase != CallPhase.ended && mounted) {
      _reload();
    }
    _lastPhase = p;
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        title: Text(i18n.t('earnings_stats')),
      ),
      body: AuroraBackground(
        child: SafeArea(
          child: Frame(
            maxWidth: kColumnWidth,
            child: FutureBuilder<Map<String, dynamic>>(
              future: _stats,
              builder: (context, snap) {
                final List<Widget> children;
                if (snap.hasData) {
                  children = [
                    _statsSection(
                      i18n,
                      text,
                      snap.data!,
                      earnings: false,
                      flushTop: true,
                    ),
                    _statsSection(i18n, text, snap.data!, earnings: true),
                  ];
                } else if (snap.hasError) {
                  children = [
                    GlassCard(
                      padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              i18n.t('error_generic'),
                              style: text.bodyMedium?.copyWith(
                                color: AppColors.muted,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _reload,
                            icon: const Icon(Icons.refresh_rounded),
                            label: Text(i18n.t('try_again')),
                          ),
                        ],
                      ),
                    ),
                  ];
                } else {
                  children = const [BoneStats(big: true), BoneStats()];
                }
                return RefreshIndicator(
                  onRefresh: () async {
                    _reload();
                    try {
                      await _stats;
                    } catch (_) {}
                  },
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
                    children: children,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _statsSection(
    I18n i18n,
    TextTheme text,
    Map<String, dynamic> d, {
    required bool earnings,
    bool flushTop = false,
  }) {
    final st = Map<String, dynamic>.from(d['stats'] ?? const {});
    final earner = d['earner'] == null
        ? null
        : Map<String, dynamic>.from(d['earner']);
    final gifts = Map<String, dynamic>.from(d['gifts'] ?? const {});
    final wallet = context.watch<WalletService>();
    int n(Map m, String k) => (m[k] as num?)?.toInt() ?? 0;
    final earned = n(gifts, 'earned');
    final received = n(gifts, 'received');
    final keepPct = (10000 - wallet.platformCutBps) ~/ 100;
    final talk = Map<String, dynamic>.from(d['talk'] ?? const {});

    Widget pair(Widget a, Widget b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: a),
        const SizedBox(width: 14),
        Expanded(child: b),
      ],
    );
    Widget heading(String t, {bool first = false}) => Padding(
      padding: EdgeInsets.fromLTRB(4, first ? 4 : 24, 4, 12),
      child: Text(
        t,
        style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
      ),
    );

    if (!earnings) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading(i18n.t('your_stats'), first: flushTop),
          pair(
            StatTile(
              icon: Icons.graphic_eq_rounded,
              label: i18n.t('total_talk'),
              value: formatDuration(n(st, 'total_seconds')),
              colors: AppColors.forName('a'),
            ),
            StatTile(
              icon: Icons.call_rounded,
              label: i18n.t('calls_count'),
              value: '${n(st, 'calls_count')}',
              colors: AppColors.forName('b'),
            ),
          ),
          const SizedBox(height: 14),
          pair(
            StatTile(
              icon: Icons.star_rounded,
              label: i18n.t('long_calls'),
              value: '${n(st, 'long_calls_count')}',
              colors: AppColors.forName('c'),
            ),
            StatTile(
              icon: Icons.timer_rounded,
              label: i18n.t('longest_call'),
              value: formatDuration(n(st, 'longest_call_seconds')),
              colors: AppColors.forName('d'),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading(i18n.t('earnings')),
        if (wallet.giftsEnabled)
          GlassCard(
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: AppColors.warm,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  alignment: Alignment.center,
                  child: const Text('🎁', style: TextStyle(fontSize: 26)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.t('gifts_earned'),
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                      Text(
                        wallet.format(earned),
                        style: text.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        received == 0
                            ? '${i18n.t('earn_with_gifts')} ${i18n.t('gift_share', {'pct': '$keepPct'})}'
                            : '${i18n.t('gifts_received_n', {'n': '$received'})} · ${i18n.t('gift_share', {'pct': '$keepPct'})}',
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        if (wallet.talkEnabled) ...[
          const SizedBox(height: 14),
          GlassCard(
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: AppColors.brand,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.phone_in_talk_rounded,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.t('talk_earnings'),
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                      Text(
                        wallet.format(n(talk, 'earned')),
                        style: text.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${i18n.t('talk_minutes_n', {'n': '${n(talk, 'minutes')}'})} · ${i18n.t('talk_rate_hint', {'pct': '${(10000 - wallet.talkCutBps) ~/ 100}'})}',
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        if (earner != null) ...[
          const SizedBox(height: 14),
          EarnerCard(i18n: i18n, stats: st, earner: earner),
        ],
      ],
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

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/presence.dart';
import '../theme.dart';
import 'shimmer.dart';

/// "● 128 online · 40 talking now", with a pulsing live dot. [compact] shows
/// only icons and numbers ("● 128  📞 40"); tapping it explains them.
class OnlineBadge extends StatelessWidget {
  const OnlineBadge({
    super.key,
    this.showTalking = true,
    this.onDark = false,
    this.compact = false,
  });
  final bool showTalking;
  final bool onDark;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.watch<Presence>();
    final i18n = context.watch<I18n>();
    final online = p.online;
    final fg = onDark ? Colors.white : AppColors.ink;
    final muted = onDark ? Colors.white70 : AppColors.muted;
    if (compact && online != null) return _compact(context, p, i18n, fg, muted);

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      child: online == null
          // Until the first count comes: a pill of the same size.
          ? Shimmer(
              key: const ValueKey('loading'),
              child: Bone(width: compact ? 72 : 150, height: 34, radius: 20),
            )
          : Container(
              key: const ValueKey('badge'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: onDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.white.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(20),
                boxShadow: onDark
                    ? null
                    : [
                        BoxShadow(
                          color: AppColors.violet.withValues(alpha: 0.1),
                          blurRadius: 14,
                        ),
                      ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _LiveDot(),
                  const SizedBox(width: 8),
                  _AnimatedCount(
                    value: online,
                    builder: (n) => Text(
                      i18n.t('online_now', {'count': compactCount(n)}),
                      style: TextStyle(
                        color: fg,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  if (showTalking && p.talking > 0) ...[
                    Text('  ·  ', style: TextStyle(color: muted, fontSize: 13)),
                    Flexible(
                      child: _AnimatedCount(
                        value: p.talking,
                        builder: (n) => Text(
                          i18n.t('talking_now', {'count': compactCount(n)}),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: muted, fontSize: 13),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _compact(
    BuildContext context,
    Presence p,
    I18n i18n,
    Color fg,
    Color muted,
  ) {
    final style = TextStyle(
      color: fg,
      fontWeight: FontWeight.w700,
      fontSize: 13,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    void explain() => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.people_alt_rounded, color: AppColors.violet),
        title: Text(i18n.t('online_info_title')),
        content: Text(
          i18n.t('online_info_body', {
            'online': compactCount(p.online ?? 0),
            'talking': compactCount(p.talking),
          }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(i18n.t('got_it')),
          ),
        ],
      ),
    );
    return Material(
      color: onDark
          ? Colors.white.withValues(alpha: 0.14)
          : Colors.white.withValues(alpha: 0.85),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: explain,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const _LiveDot(),
              const SizedBox(width: 6),
              _AnimatedCount(
                value: p.online ?? 0,
                builder: (n) => Text(compactCount(n), style: style),
              ),
              if (showTalking) ...[
                const SizedBox(width: 12),
                Icon(Icons.phone_in_talk_rounded, size: 15, color: muted),
                const SizedBox(width: 4),
                _AnimatedCount(
                  value: p.talking,
                  builder: (n) => Text(compactCount(n), style: style),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Counts up/down smoothly when the number changes.
class _AnimatedCount extends StatelessWidget {
  const _AnimatedCount({required this.value, required this.builder});
  final int value;
  final Widget Function(int) builder;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: value.toDouble()),
    duration: const Duration(milliseconds: 600),
    curve: Curves.easeOut,
    builder: (_, v, _) => builder(v.round()),
  );
}

class _LiveDot extends StatefulWidget {
  const _LiveDot();

  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 14,
    height: 14,
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 6 + 8 * _c.value,
            height: 6 + 8 * _c.value,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.mint.withValues(alpha: 0.5 * (1 - _c.value)),
            ),
          ),
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.mint,
            ),
          ),
        ],
      ),
    ),
  );
}

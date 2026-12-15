import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../theme.dart';
import 'shimmer.dart';

/// A pill switch for "Take calls": when on, friends (and anyone, with a
/// public profile) can call me. Sits next to the online count on Home.
class TakeCallsChip extends StatefulWidget {
  const TakeCallsChip({super.key, this.compact = false});

  /// Icon and switch only, for narrow phones; the tap's popup explains it.
  final bool compact;

  @override
  State<TakeCallsChip> createState() => _TakeCallsChipState();
}

class _TakeCallsChipState extends State<TakeCallsChip>
    with SingleTickerProviderStateMixin {
  // Spins a light around the border while calls are off, inviting a tap.
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fs = context.watch<FriendsService>();
    final i18n = context.watch<I18n>();
    // Until my setting loads: a pill of the same size.
    if (!fs.loaded) {
      return Shimmer(
        child: Bone(width: widget.compact ? 72 : 130, height: 36, radius: 20),
      );
    }
    final on = fs.callsOpen;
    if (on && _spin.isAnimating) {
      _spin.stop();
    } else if (!on && !_spin.isAnimating) {
      _spin.repeat();
    }

    // Asks first, explaining what the switch means, then saves.
    Future<void> toggle() async {
      final key = on ? 'take_calls_off' : 'take_calls_on';
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: Icon(
            on ? Icons.phone_disabled_rounded : Icons.phone_in_talk_rounded,
            color: on ? AppColors.muted : const Color(0xFF12A579),
          ),
          title: Text(i18n.t('${key}_title')),
          content: Text(i18n.t('${key}_body')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(i18n.t('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(i18n.t(on ? 'turn_off' : 'turn_on')),
            ),
          ],
        ),
      );
      if (ok != true) return;
      try {
        await fs.setCallsOpen(!on);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(i18n.error(e))));
        }
      }
    }

    final chip = Semantics(
      toggled: on,
      label: i18n.t('friend_calls_hint'),
      child: Material(
        color: on ? AppColors.mint.withValues(alpha: 0.2) : Colors.white,
        shape: StadiumBorder(
          side: on
              ? BorderSide(color: AppColors.mint.withValues(alpha: 0.6))
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: toggle,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  on
                      ? Icons.phone_in_talk_rounded
                      : Icons.phone_disabled_rounded,
                  size: 16,
                  color: on ? const Color(0xFF12A579) : AppColors.muted,
                ),
                if (!widget.compact) ...[
                  const SizedBox(width: 6),
                  Text(
                    i18n.t('friend_calls'),
                    style: TextStyle(
                      color: on ? const Color(0xFF0E8A63) : AppColors.ink,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ],
                SizedBox(
                  height: 30,
                  child: FittedBox(
                    child: Switch(
                      value: on,
                      onChanged: (_) => toggle(),
                      activeTrackColor: const Color(0xFF12A579),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (on) return chip;
    return AnimatedBuilder(
      animation: _spin,
      builder: (context, child) => Container(
        padding: const EdgeInsets.all(2),
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          gradient: SweepGradient(
            transform: GradientRotation(_spin.value * 2 * math.pi),
            colors: [
              AppColors.violet.withValues(alpha: 0.15),
              AppColors.rose,
              AppColors.violet,
              AppColors.violet.withValues(alpha: 0.15),
              AppColors.violet.withValues(alpha: 0.15),
            ],
            stops: const [0, 0.12, 0.25, 0.4, 1],
          ),
        ),
        child: child,
      ),
      child: chip,
    );
  }
}

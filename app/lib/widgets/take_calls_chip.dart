import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../theme.dart';

/// A pill switch for "Take calls": when on, friends (and anyone, with a
/// public profile) can call me. Sits next to the online count on Home.
class TakeCallsChip extends StatelessWidget {
  const TakeCallsChip({super.key});

  @override
  Widget build(BuildContext context) {
    final fs = context.watch<FriendsService>();
    final i18n = context.watch<I18n>();
    if (!fs.loaded) return const SizedBox.shrink();
    final on = fs.callsOpen;

    void toggle() => fs.setCallsOpen(!on).catchError((Object e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(i18n.error(e))));
      }
    });

    return Semantics(
      toggled: on,
      label: i18n.t('friend_calls_hint'),
      child: Material(
        color: on
            ? AppColors.mint.withValues(alpha: 0.2)
            : Colors.white.withValues(alpha: 0.85),
        shape: StadiumBorder(
          side: BorderSide(
            color: on
                ? AppColors.mint.withValues(alpha: 0.6)
                : AppColors.violet.withValues(alpha: 0.12),
          ),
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
                const SizedBox(width: 6),
                Text(
                  i18n.t('friend_calls'),
                  style: TextStyle(
                    color: on ? const Color(0xFF0E8A63) : AppColors.ink,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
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
  }
}

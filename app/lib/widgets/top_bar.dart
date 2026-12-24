import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import 'fancy.dart';
import 'shimmer.dart';

/// Every main page uses the same frame, so the top bar and the content line
/// up the same way on Home, Friends, Wallet and Profile.
const kFrameWidth = 1100.0;

/// From this width pages use their side-by-side (desktop) layout.
const kWideLayout = 900.0;

/// Width of the left column of side-by-side pages.
const kSideWidth = 420.0;

/// Below kWideLayout, single-column pages are at most this wide.
const kColumnWidth = 640.0;

/// Centres [child] in the shared frame with the shared side padding.
class Frame extends StatelessWidget {
  const Frame({
    super.key,
    required this.child,
    this.maxWidth = kFrameWidth,
    this.padding = const EdgeInsets.symmetric(horizontal: 20),
  });
  final Widget child;
  final double maxWidth;

  /// Space around the child. A scroll view clips at its own edges: give it
  /// none here and put the space inside it instead, so glows and shadows
  /// near the sides aren't cut.
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Padding(padding: padding, child: child),
    ),
  );
}

enum AppTab { home, rooms, friends, wallet, profile }

/// The bar on top of every main page: me on the left; on wide screens the
/// page buttons on the right, then the balance and the menu.
class TopBar extends StatelessWidget {
  const TopBar({
    super.key,
    required this.tab,
    required this.onTab,
    required this.wide,
  });
  final AppTab tab;
  final ValueChanged<AppTab> onTab;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final me = context.watch<Session>().me!;
    final text = Theme.of(context).textTheme;
    return Frame(
      child: SizedBox(
        height: 72,
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: i18n.t('my_profile'),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(32),
                    onTap: () => onTab(AppTab.profile),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(0, 4, 12, 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GradientAvatar(
                            name: me.displayName,
                            size: 48,
                            imageUrl: me.avatarUrl,
                          ),
                          const SizedBox(width: 12),
                          Flexible(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.only(bottom: 2),
                                  child: Wordmark(height: 14),
                                ),
                                Text(
                                  me.displayName,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (wide) ...[
              _NavButton(
                icon: Icons.home_rounded,
                label: i18n.t('nav_home'),
                selected: tab == AppTab.home,
                onTap: () => onTab(AppTab.home),
              ),
              const SizedBox(width: 8),
              _NavButton(
                icon: Icons.podcasts_rounded,
                label: i18n.t('nav_rooms'),
                selected: tab == AppTab.rooms,
                onTap: () => onTab(AppTab.rooms),
              ),
              const SizedBox(width: 8),
              _NavButton(
                icon: Icons.chat_bubble_rounded,
                label: i18n.t('nav_chats'),
                selected: tab == AppTab.friends,
                badge: context.watch<FriendsService>().badge,
                onTap: () => onTab(AppTab.friends),
              ),
              const SizedBox(width: 8),
            ],
            BalancePill(
              selected: tab == AppTab.wallet,
              onTap: () => onTab(AppTab.wallet),
            ),
          ],
        ),
      ),
    );
  }
}

BoxDecoration _pill(bool selected) => BoxDecoration(
  color: selected
      ? AppColors.rose.withValues(alpha: 0.14)
      : Colors.white.withValues(alpha: 0.85),
  borderRadius: BorderRadius.circular(22),
  border: Border.all(
    color: selected
        ? AppColors.rose.withValues(alpha: 0.5)
        : Colors.transparent,
  ),
  boxShadow: [
    BoxShadow(color: AppColors.violet.withValues(alpha: 0.1), blurRadius: 12),
  ],
);

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge = 0,
  });
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.rose : AppColors.ink;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Ink(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: _pill(selected),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Badge(
                isLabelVisible: badge > 0,
                label: Text(badge > 99 ? '99+' : '$badge'),
                backgroundColor: AppColors.rose,
                child: Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Wallet balance, always in view; tap for the wallet.
class BalancePill extends StatelessWidget {
  const BalancePill({super.key, required this.onTap, this.selected = false});
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final wallet = context.watch<WalletService>();
    // Loading: a pill-shaped shimmer where the balance will be.
    if (!wallet.loaded && !wallet.loadFailed) {
      return const Shimmer(child: Bone(width: 92, height: 44, radius: 22));
    }
    if (!wallet.loaded || !wallet.enabled) return const SizedBox.shrink();
    return Tooltip(
      message: context.read<I18n>().t('wallet_title'),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: Ink(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: _pill(selected),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CoinStack(size: 26),
                const SizedBox(width: 6),
                Text(
                  wallet.coinNumber(wallet.balance),
                  style: TextStyle(
                    color: selected ? AppColors.rose : AppColors.ink,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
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

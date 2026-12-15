import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/wallet_screen.dart';
import '../services/i18n.dart';
import '../services/wallet.dart';

/// Round gift button shown beside the emoji bar during a call.
class GiftButton extends StatelessWidget {
  const GiftButton({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: context.read<I18n>().t('send_gift'),
    child: GestureDetector(
      onTap: onPressed,
      child: Container(
        width: 54,
        height: 54,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: const LinearGradient(
            colors: [Color(0xFFFFC94D), Color(0xFFFF8A65)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFFFB04D).withValues(alpha: 0.5),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: const Icon(
          Icons.card_giftcard_rounded,
          color: Colors.white,
          size: 28,
        ),
      ),
    ),
  );
}

/// Picks a gift. Returns the gift id, or null if dismissed.
Future<String?> showGiftSheet(BuildContext context) {
  context.read<WalletService>().refresh().catchError((_) {});
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: const Color(0xFF1E1A33),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) => const _GiftSheet(),
  );
}

class _GiftSheet extends StatelessWidget {
  const _GiftSheet();

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    i18n.t('send_gift'),
                    style: text.titleLarge?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.account_balance_wallet_rounded,
                        color: Color(0xFFFFC94D),
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        wallet.format(wallet.balance),
                        style: text.labelLarge?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFFFC94D),
                  ),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const WalletScreen()),
                  ),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: Text(i18n.t('add_money')),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (!wallet.giftsEnabled && wallet.loaded)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  i18n.t('gifts_disabled'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70),
                ),
              )
            else
              GridView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  // Tall enough for the tile's emoji, name and price at the
                  // phone's font size, not a fixed shape that clips them.
                  mainAxisExtent: _GiftTile.height(context),
                ),
                children: [
                  for (final g in wallet.gifts)
                    _GiftTile(
                      gift: g,
                      name: i18n.t('gift_${g.id}'),
                      price: wallet.format(g.price),
                      affordable: wallet.balance >= g.price,
                      onTap: () => Navigator.pop(context, g.id),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _GiftTile extends StatelessWidget {
  const _GiftTile({
    required this.gift,
    required this.name,
    required this.price,
    required this.affordable,
    required this.onTap,
  });
  final GiftItem gift;
  final String name, price;
  final bool affordable;
  final VoidCallback onTap;

  /// Padding, the emoji, the name and the price, with the phone's text scale.
  static double height(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    return 16 +
        4 +
        2 +
        6 +
        scale.scale(34) * 1.3 +
        scale.scale(12) * 1.4 +
        scale.scale(13) * 1.4;
  }

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white.withValues(alpha: 0.06),
    borderRadius: BorderRadius.circular(18),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Opacity(
        opacity: affordable ? 1 : 0.45,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(gift.emoji, style: const TextStyle(fontSize: 34)),
              const SizedBox(height: 4),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
              const SizedBox(height: 2),
              Text(
                price,
                style: const TextStyle(
                  color: Color(0xFFFFC94D),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Colour used for gift accents (kept here so the call screen matches).
const giftGold = Color(0xFFFFC94D);

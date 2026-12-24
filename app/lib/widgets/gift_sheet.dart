import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/wallet_screen.dart';
import '../services/i18n.dart';
import '../services/wallet.dart';
import 'fancy.dart';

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

/// A gift picked in the chat sheet: to send, or to ask the friend for.
typedef GiftPick = ({String id, bool ask});

/// Picks a gift to send (in a call). Returns the gift id, or null.
Future<String?> showGiftSheet(BuildContext context) async =>
    (await _showSheet(context, null))?.id;

/// Picks a gift in a chat: to send to [friendName], or to ask them for
/// (they pay, I get it). Null if dismissed.
Future<GiftPick?> showChatGiftSheet(
  BuildContext context, {
  required String friendName,
}) => _showSheet(context, friendName);

Future<GiftPick?> _showSheet(BuildContext context, String? askName) {
  context.read<WalletService>().refresh().catchError((_) {});
  return showModalBottomSheet<GiftPick>(
    context: context,
    backgroundColor: const Color(0xFF1E1A33),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) => _GiftSheet(askName: askName),
  );
}

class _GiftSheet extends StatefulWidget {
  const _GiftSheet({this.askName});

  /// In a chat: the friend's name, and Send / Ask tabs. Null in a call.
  final String? askName;

  @override
  State<_GiftSheet> createState() => _GiftSheetState();
}

class _GiftSheetState extends State<_GiftSheet> {
  bool _ask = false;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final text = Theme.of(context).textTheme;
    final askName = widget.askName;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              i18n.t(_ask ? 'ask_gift' : 'send_gift'),
              style: text.titleLarge?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (askName != null) ...[
              const SizedBox(height: 12),
              _Tabs(
                labels: [i18n.t('gift_tab_send'), i18n.t('gift_tab_ask')],
                selected: _ask ? 1 : 0,
                onSelect: (i) => setState(() => _ask = i == 1),
              ),
            ],
            const SizedBox(height: 10),
            // Asking: they pay, so my balance doesn't matter.
            if (_ask)
              Text(
                i18n.t('ask_gift_hint', {'name': askName ?? ''}),
                style: text.bodyMedium?.copyWith(color: Colors.white70),
              )
            else
              // Balance on the left, "Add money" on the right.
              Row(
                children: [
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
                        const CoinIcon(size: 18),
                        const SizedBox(width: 6),
                        Text(
                          wallet.coinNumber(wallet.balance),
                          style: text.labelLarge?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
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
                      price: wallet.coinNumber(g.price),
                      affordable: _ask || wallet.balance >= g.price,
                      onTap: () => Navigator.pop<GiftPick>(context, (
                        id: g.id,
                        ask: _ask,
                      )),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Two pill tabs (Send | Ask) on the dark sheet.
class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.labels,
    required this.selected,
    required this.onSelect,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(24),
    ),
    child: Row(
      children: [
        for (var i = 0; i < labels.length; i++)
          Expanded(
            child: GestureDetector(
              onTap: () => onSelect(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: i == selected ? giftGold : Colors.transparent,
                  borderRadius: BorderRadius.circular(20),
                ),
                alignment: Alignment.center,
                child: Text(
                  labels[i],
                  style: TextStyle(
                    color: i == selected
                        ? const Color(0xFF1E1A33)
                        : Colors.white70,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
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
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CoinIcon(size: 13),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      price,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFFFC94D),
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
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

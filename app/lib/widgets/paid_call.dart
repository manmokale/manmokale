import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/wallet_screen.dart';
import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/wallet.dart';
import 'call_overlay.dart';

/// Calls someone directly: a friend, or a public profile from People. When
/// they charge by the minute, first shows the rate and what the wallet covers,
/// and offers to add money when it doesn't cover a minute.
Future<void> startDirectCall(BuildContext context, Peer peer) async {
  final calls = context.read<CallService>();
  if (calls.busy) {
    CallUi.open(); // already on a call or searching: go back to it
    return;
  }
  if (peer.rate > 0) {
    final wallet = context.read<WalletService>();
    try {
      await wallet.refresh();
    } catch (_) {}
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _PaidCallDialog(peer: peer),
    );
    if (ok != true || !context.mounted) return;
    if (wallet.balance < peer.rate) {
      await Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const WalletScreen()));
      return;
    }
  }
  if (calls.busy) return;
  calls.callFriend(peer);
  CallUi.open();
}

class _PaidCallDialog extends StatelessWidget {
  const _PaidCallDialog({required this.peer});
  final Peer peer;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final text = Theme.of(context).textTheme;
    final rate = wallet.format(peer.rate);
    final minutes = wallet.balance ~/ peer.rate;
    final enough = minutes > 0;
    return AlertDialog(
      icon: const Icon(Icons.payments_rounded),
      title: Text(i18n.t('paid_call')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(i18n.t('paid_call_body', {'name': peer.name, 'amount': rate})),
          const SizedBox(height: 14),
          Text(
            enough
                ? i18n.t('balance_covers', {
                    'balance': wallet.format(wallet.balance),
                    'n': '$minutes',
                  })
                : i18n.t('need_balance', {'amount': rate}),
            style: text.titleSmall?.copyWith(
              color: enough ? null : Theme.of(context).colorScheme.error,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(i18n.t('cancel')),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(context, true),
          icon: Icon(enough ? Icons.call_rounded : Icons.add_rounded),
          label: Text(
            enough
                ? i18n.t('call_rate', {'amount': rate})
                : i18n.t('add_money'),
          ),
        ),
      ],
    );
  }
}

/// "₹5/min", or "Free".
String rateLabel(BuildContext context, int rate) {
  final i18n = context.read<I18n>();
  if (rate <= 0) return i18n.t('free_call');
  return i18n.t('per_min', {
    'amount': context.read<WalletService>().format(rate),
  });
}

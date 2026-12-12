import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import 'dummy_checkout.dart';

/// Balance, add money, and the transaction history.
class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  int? _amount;
  bool _paying = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<WalletService>().refresh();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  Future<void> _add(int amount) async {
    setState(() => _paying = true);
    await addMoney(context, amount);
    if (mounted) setState(() => _paying = false);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final text = Theme.of(context).textTheme;
    final amounts = wallet.topupAmounts;
    final picked =
        _amount ?? (amounts.length > 1 ? amounts[1] : amounts.firstOrNull);

    return Scaffold(
      appBar: AppBar(title: Text(i18n.t('wallet_title'))),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            if (wallet.testMode)
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF4D6),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.science_rounded,
                      color: Color(0xFF9A6700),
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        i18n.t('test_mode_banner'),
                        style: text.bodyMedium?.copyWith(
                          color: const Color(0xFF7A5200),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                gradient: AppColors.brand,
                borderRadius: BorderRadius.circular(28),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.violet.withValues(alpha: 0.35),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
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
                          i18n.t('wallet_balance'),
                          style: text.titleSmall?.copyWith(
                            color: Colors.white70,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          wallet.loaded ? wallet.format(wallet.balance) : '—',
                          style: text.displaySmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.account_balance_wallet_rounded,
                    color: Colors.white,
                    size: 44,
                  ),
                ],
              ),
            ),
            if (wallet.enabled && amounts.isNotEmpty) ...[
              const SizedBox(height: 24),
              Text(
                i18n.t('add_money'),
                style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                i18n.t('choose_amount'),
                style: text.bodyMedium?.copyWith(color: AppColors.muted),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final a in amounts)
                    ChoiceChip(
                      label: Text(wallet.format(a)),
                      selected: a == picked,
                      onSelected: (_) => setState(() => _amount = a),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              GradientButton(
                label: picked == null
                    ? i18n.t('add_money')
                    : '${i18n.t('add_money')} · ${wallet.format(picked)}',
                icon: Icons.add_card_rounded,
                loading: _paying,
                onPressed: picked == null ? null : () => _add(picked),
              ),
            ],
            const SizedBox(height: 28),
            Text(
              i18n.t('wallet_history'),
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            if (wallet.loaded && wallet.history.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text(
                  i18n.t('wallet_empty'),
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(color: AppColors.muted),
                ),
              ),
            for (final e in wallet.history) _Tx(e: e, i18n: i18n, w: wallet),
          ],
        ),
      ),
    );
  }
}

class _Tx extends StatelessWidget {
  const _Tx({required this.e, required this.i18n, required this.w});
  final Map<String, dynamic> e;
  final I18n i18n;
  final WalletService w;

  @override
  Widget build(BuildContext context) {
    final kind = e['kind'] as String;
    final amount = (e['amount'] as num).toInt();
    final meta = Map<String, dynamic>.from(e['meta'] ?? const {});
    final emoji = meta['emoji'] as String?;
    final giftId = meta['gift_id'] as String?;
    final title = switch (kind) {
      'topup' => i18n.t('tx_topup'),
      'gift_sent' => i18n.t('tx_gift_sent'),
      'gift_earning' => i18n.t('tx_gift_earning'),
      _ => i18n.t('tx_other'),
    };
    final when = DateTime.tryParse(e['created_at'] ?? '')?.toLocal();
    final credit = amount >= 0;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: (credit ? AppColors.mint : AppColors.rose).withValues(
                alpha: 0.14,
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: emoji != null
                ? Text(emoji, style: const TextStyle(fontSize: 24))
                : Icon(
                    Icons.add_card_rounded,
                    color: credit ? const Color(0xFF12A37A) : AppColors.rose,
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  giftId != null ? '$title · ${i18n.t('gift_$giftId')}' : title,
                  style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (when != null)
                  Text(
                    '${when.day}/${when.month}/${when.year}  '
                    '${when.hour.toString().padLeft(2, '0')}:${when.minute.toString().padLeft(2, '0')}',
                    style: text.bodySmall?.copyWith(color: AppColors.muted),
                  ),
              ],
            ),
          ),
          Text(
            '${credit ? '+' : '−'}${w.format(amount.abs())}',
            style: text.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
              color: credit ? const Color(0xFF12A37A) : AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }
}

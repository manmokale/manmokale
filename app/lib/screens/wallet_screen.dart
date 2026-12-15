import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'stats_screen.dart';
import '../services/i18n.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/top_bar.dart';
import 'dummy_checkout.dart';
import '../widgets/shimmer.dart';

/// Balance, add money, and the transaction history.
class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key, this.embedded = false, this.onBack});

  /// The Wallet tab of HomeShell (which draws the top bar). Otherwise a page
  /// of its own with a back button (from a call).
  /// A tab on phones: shows a header whose back arrow calls this (to Home).
  final VoidCallback? onBack;
  final bool embedded;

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

  // Runs from initState too, so the messenger is looked up only after the
  // await: inherited widgets can't be read before initState completes.
  Future<void> _refresh() async {
    final i18n = context.read<I18n>();
    try {
      await context.read<WalletService>().refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(i18n.error(e))));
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
    final wide = MediaQuery.sizeOf(context).width >= kWideLayout;

    final banner = wallet.testMode
        ? Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
          )
        : null;

    final balance = _BalanceCard(
      label: i18n.t('wallet_balance'),
      value: wallet.loaded ? wallet.format(wallet.balance) : '—',
      tall: wide,
    );

    // My talk stats and earnings live on their own page.
    final statsLink = GlassCard(
      padding: EdgeInsets.zero,
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            gradient: AppColors.brand,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.insights_rounded,
            color: Colors.white,
            size: 22,
          ),
        ),
        title: Text(
          i18n.t('earnings_stats'),
          style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        trailing: const Icon(
          Icons.chevron_right_rounded,
          color: AppColors.muted,
        ),
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const StatsScreen())),
      ),
    );

    final addMoney = wallet.enabled && amounts.isNotEmpty
        ? _Panel(
            children: [
              Text(
                i18n.t('add_money'),
                style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(
                i18n.t('choose_amount'),
                style: text.bodyMedium?.copyWith(color: AppColors.muted),
              ),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (context, c) {
                  const gap = 10.0;
                  final cols = amounts.length.clamp(1, 4);
                  final w = (c.maxWidth - gap * (cols - 1)) / cols;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final a in amounts)
                        SizedBox(
                          width: w,
                          child: _AmountTile(
                            label: wallet.format(a),
                            selected: a == picked,
                            onTap: () => setState(() => _amount = a),
                          ),
                        ),
                    ],
                  );
                },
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
          )
        : null;

    final historyTitle = Text(
      i18n.t('wallet_history'),
      style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
    final empty = Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: [
          Icon(
            Icons.receipt_long_rounded,
            size: 44,
            color: AppColors.violet.withValues(alpha: 0.3),
          ),
          const SizedBox(height: 10),
          Text(
            i18n.t('wallet_empty'),
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: AppColors.muted),
          ),
        ],
      ),
    );
    final txs = [
      for (final (i, e) in wallet.history.indexed) ...[
        if (i > 0) const Divider(height: 1, indent: 58),
        _Tx(e: e, i18n: i18n, w: wallet),
      ],
    ];

    final Widget body;
    if (wide) {
      body = Frame(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: kSideWidth,
                child: ListView(
                  children: [
                    ?banner,
                    balance,
                    if (addMoney != null) ...[
                      const SizedBox(height: 20),
                      addMoney,
                    ],
                    const SizedBox(height: 14),
                    statsLink,
                  ],
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: _Panel(
                  expand: true,
                  children: [
                    historyTitle,
                    const SizedBox(height: 8),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            if (!wallet.loaded)
                              const BoneList(count: 5, trailing: true),
                            if (wallet.loaded && wallet.history.isEmpty) empty,
                            ...txs,
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _refresh,
        child: Frame(
          maxWidth: kColumnWidth,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
            children: [
              ?banner,
              balance,
              if (addMoney != null) ...[const SizedBox(height: 20), addMoney],
              const SizedBox(height: 14),
              statsLink,
              const SizedBox(height: 20),
              _Panel(
                children: [
                  historyTitle,
                  const SizedBox(height: 8),
                  if (!wallet.loaded) const BoneList(count: 5, trailing: true),
                  if (wallet.loaded && wallet.history.isEmpty) empty,
                  ...txs,
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (widget.embedded) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: widget.onBack == null
            ? null
            : AppBar(
                backgroundColor: Colors.transparent,
                surfaceTintColor: Colors.transparent,
                leading: BackButton(onPressed: widget.onBack),
                title: Text(i18n.t('wallet_title')),
              ),
        body: body,
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(i18n.t('wallet_title'))),
      body: body,
    );
  }
}

/// The balance, big, on the brand gradient.
class _BalanceCard extends StatelessWidget {
  const _BalanceCard({
    required this.label,
    required this.value,
    this.tall = false,
  });
  final String label, value;
  final bool tall;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Container(
      height: tall ? 190 : null,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: AppColors.brand,
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: AppColors.violet.withValues(alpha: 0.3),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        children: [
          // A soft circle for depth, like a card.
          Positioned(
            right: -30,
            bottom: -70,
            child: Container(
              width: 180,
              height: 180,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: text.titleSmall?.copyWith(color: Colors.white70),
                      ),
                    ),
                    const Icon(
                      Icons.account_balance_wallet_rounded,
                      color: Colors.white,
                      size: 30,
                    ),
                  ],
                ),
                if (tall) const Spacer() else const SizedBox(height: 8),
                Text(
                  value,
                  style: text.displaySmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A white rounded section.
class _Panel extends StatelessWidget {
  const _Panel({required this.children, this.expand = false});
  final List<Widget> children;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.violet.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: children,
      ),
    );
  }
}

class _AmountTile extends StatelessWidget {
  const _AmountTile({
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppColors.violet.withValues(alpha: 0.08)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected
              ? AppColors.violet
              : AppColors.muted.withValues(alpha: 0.25),
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: selected ? AppColors.violet : AppColors.ink,
            ),
          ),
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
      'talk_charge' =>
        '${i18n.t('tx_talk_charge')} · ${meta['minutes'] ?? 1} min',
      'talk_earning' =>
        '${i18n.t('tx_talk_earning')} · ${meta['minutes'] ?? 1} min',
      'media_purchase' => i18n.t('tx_media_purchase'),
      'media_earning' => i18n.t('tx_media_earning'),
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

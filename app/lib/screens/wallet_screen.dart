import 'package:flutter/services.dart';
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

/// The two wallets (deposit, with add money; earnings, with withdraw),
/// withdrawals, and the transaction history.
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

    final deposit = _BalanceCard(
      label: i18n.t('wallet_deposit'),
      hint: i18n.t('wallet_deposit_hint'),
      value: wallet.loaded ? wallet.coinNumber(wallet.balance) : '—',
      icon: Icons.account_balance_wallet_rounded,
      gradient: AppColors.brand,
    );
    final earnings = _BalanceCard(
      label: i18n.t('wallet_earnings'),
      hint: i18n.t('wallet_earnings_hint'),
      value: wallet.loaded ? wallet.coinNumber(wallet.earnings) : '—',
      icon: Icons.savings_rounded,
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF12A37A), Color(0xFF2EC4B6)],
      ),
      action: wallet.payoutsEnabled
          ? FilledButton.icon(
              onPressed: () => showWithdrawSheet(context),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: const Color(0xFF0E7D5E),
              ),
              icon: const Icon(Icons.north_east_rounded, size: 18),
              label: Text(i18n.t('withdraw')),
            )
          : null,
    );
    final balance = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [deposit, const SizedBox(height: 14), earnings],
    );
    final withdrawals = wallet.payouts.isEmpty
        ? null
        : _Panel(
            children: [
              Text(
                i18n.t('withdrawals'),
                style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              for (final (i, p) in wallet.payouts.indexed) ...[
                if (i > 0) const Divider(height: 1),
                _PayoutRow(p: p, i18n: i18n, w: wallet),
              ],
            ],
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
                '${i18n.t('choose_amount')} · ${i18n.t('coin_rate')}',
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
                            label: wallet.coinNumber(a),
                            sub: wallet.formatRupees(a),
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
                    : i18n.t('buy_coins_pay', {
                        'coins': wallet.format(picked),
                        'rupees': wallet.formatRupees(picked),
                      }),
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
                    if (withdrawals != null) ...[
                      const SizedBox(height: 14),
                      withdrawals,
                    ],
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
              if (withdrawals != null) ...[
                const SizedBox(height: 14),
                withdrawals,
              ],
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

/// One wallet's balance, big, on a gradient, with what it's for.
class _BalanceCard extends StatelessWidget {
  const _BalanceCard({
    required this.label,
    required this.hint,
    required this.value,
    required this.icon,
    required this.gradient,
    this.action,
  });
  final String label, hint, value;
  final IconData icon;
  final Gradient gradient;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final color = gradient.colors.first;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.3),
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
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: text.titleSmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(icon, color: Colors.white, size: 28),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CoinStack(size: 46),
                            const SizedBox(width: 10),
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
                    ),
                    if (action != null) ...[const SizedBox(width: 12), action!],
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  hint,
                  style: text.bodySmall?.copyWith(color: Colors.white70),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One withdrawal: amount, where to, when, and how it's going.
class _PayoutRow extends StatefulWidget {
  const _PayoutRow({required this.p, required this.i18n, required this.w});
  final Payout p;
  final I18n i18n;
  final WalletService w;

  @override
  State<_PayoutRow> createState() => _PayoutRowState();
}

class _PayoutRowState extends State<_PayoutRow> {
  bool _busy = false;

  Future<void> _cancel() async {
    final i18n = widget.i18n;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await widget.w.cancelPayout(widget.p.id);
      messenger.showSnackBar(
        SnackBar(content: Text(i18n.t('withdraw_cancelled'))),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    final text = Theme.of(context).textTheme;
    final color = switch (p.status) {
      'paid' => const Color(0xFF12A37A),
      'failed' => AppColors.rose,
      'cancelled' => AppColors.muted,
      _ => const Color(0xFFB7791F), // requested, processing
    };
    final when = p.requestedAt;
    final details = [
      p.upi,
      if (when != null) '${when.day}/${when.month}/${when.year}',
      if (p.status == 'paid' && p.reference.isNotEmpty) p.reference,
      if (p.status == 'failed' && p.note.isNotEmpty) p.note,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      widget.i18n.t('payout_amount', {
                        'coins': widget.w.format(p.amount),
                        'rupees': widget.w.formatRupees(p.amount),
                      }),
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        widget.i18n.t('payout_${p.status}'),
                        style: text.labelSmall?.copyWith(
                          color: color,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  details,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall?.copyWith(color: AppColors.muted),
                ),
              ],
            ),
          ),
          if (p.cancellable)
            TextButton(
              onPressed: _busy ? null : _cancel,
              child: Text(widget.i18n.t('withdraw_cancel')),
            ),
        ],
      ),
    );
  }
}

/// Asks how much to withdraw and to which UPI id, and requests it.
Future<void> showWithdrawSheet(BuildContext context) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => const _WithdrawSheet(),
);

class _WithdrawSheet extends StatefulWidget {
  const _WithdrawSheet();

  @override
  State<_WithdrawSheet> createState() => _WithdrawSheetState();
}

class _WithdrawSheetState extends State<_WithdrawSheet> {
  // A UPI id (VPA): handle@bank. The server checks the same.
  static final _upiRe = RegExp(
    r'^[a-zA-Z0-9._-]{2,256}@[a-zA-Z][a-zA-Z0-9.-]{1,63}$',
  );

  late final _amount = TextEditingController();
  late final _upi = TextEditingController(
    text: context.read<WalletService>().lastUpi,
  );
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    _upi.dispose();
    super.dispose();
  }

  /// The coins typed, in paise, or null.
  int? _paise(WalletService w) {
    final r = int.tryParse(_amount.text.trim());
    return r == null ? null : r * w.paisePerCoin;
  }

  Future<void> _submit() async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final amount = _paise(wallet);
    final upi = _upi.text.trim();
    String? error;
    if (amount == null || amount < wallet.minPayout) {
      error = i18n.t('withdraw_limits', {
        'min': wallet.format(wallet.minPayout),
        'available': wallet.format(wallet.earnings),
      });
    } else if (amount > wallet.earnings) {
      error = i18n.t('insufficient_earnings');
    } else if (!_upiRe.hasMatch(upi)) {
      error = i18n.t('bad_upi_id');
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await wallet.withdraw(amount!, upi);
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('withdraw_done'))));
    } catch (e) {
      if (mounted) setState(() => _error = i18n.error(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              i18n.t('withdraw_title'),
              style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              i18n.t('withdraw_limits', {
                'min': wallet.format(wallet.minPayout),
                'available': wallet.format(wallet.earnings),
              }),
              style: text.bodyMedium?.copyWith(color: AppColors.muted),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: i18n.t('withdraw_amount'),
                border: const OutlineInputBorder(),
                // What reaches their UPI, in rupees.
                helperText: _paise(wallet) == null
                    ? i18n.t('coin_rate')
                    : i18n.t('withdraw_receive', {
                        'rupees': wallet.formatRupees(_paise(wallet)!),
                      }),
                suffixIcon: TextButton(
                  // Everything, in whole coins.
                  onPressed: () => setState(
                    () => _amount.text = '${wallet.coins(wallet.earnings)}',
                  ),
                  child: const Text('MAX'),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _upi,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: i18n.t('withdraw_upi'),
                hintText: i18n.t('withdraw_upi_hint'),
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: text.bodyMedium?.copyWith(color: AppColors.rose),
              ),
            ],
            const SizedBox(height: 18),
            GradientButton(
              label: i18n.t('withdraw'),
              icon: Icons.north_east_rounded,
              loading: _busy,
              onPressed: _busy ? null : _submit,
            ),
          ],
        ),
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
    required this.sub,
    required this.selected,
    required this.onTap,
  });
  final String label, sub;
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
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            children: [
              // The coins, big; what they cost, small.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CoinIcon(size: 18),
                    const SizedBox(width: 4),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: selected ? AppColors.violet : AppColors.ink,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                sub,
                style: const TextStyle(fontSize: 12, color: AppColors.muted),
              ),
            ],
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
      'story_purchase' => i18n.t('tx_story_purchase'),
      'story_earning' => i18n.t('tx_story_earning'),
      'room_fee' => i18n.t('tx_room_fee'),
      'room_earning' => i18n.t('tx_room_earning'),
      'payout' => i18n.t('tx_payout'),
      'payout_reversal' => i18n.t('tx_payout_reversal'),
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
                    kind.startsWith('payout')
                        ? Icons.account_balance_rounded
                        : Icons.add_card_rounded,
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
            '${credit ? '+' : '−'}${w.coinNumber(amount.abs())}',
            style: text.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
              color: credit ? const Color(0xFF12A37A) : AppColors.ink,
            ),
          ),
          const SizedBox(width: 4),
          const CoinIcon(size: 18),
        ],
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/wallet.dart';

/// Runs the "add money" flow: create an order, show the gateway's checkout,
/// verify the payment on the server. Returns true when the wallet was credited.
Future<bool> addMoney(BuildContext context, int amount) async {
  final wallet = context.read<WalletService>();
  final i18n = context.read<I18n>();
  final messenger = ScaffoldMessenger.of(context);
  final nav = Navigator.of(context);
  Map<String, dynamic> order;
  try {
    order = await wallet.createOrder(amount);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    return false;
  }
  final ok = await nav.push<bool>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => DummyCheckout(order: order),
    ),
  );
  if (ok == true) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(i18n.t('money_added', {'amount': wallet.format(amount)})),
      ),
    );
    return true;
  }
  return false;
}

enum _Stage { choose, processing, success, failed }

/// Stand-in for a payment provider's checkout page (test mode, no real money).
/// It looks like a separate provider on purpose: a real gateway's checkout
/// replaces this screen and nothing else in the flow changes.
class DummyCheckout extends StatefulWidget {
  const DummyCheckout({super.key, required this.order});
  final Map<String, dynamic> order;

  @override
  State<DummyCheckout> createState() => _DummyCheckoutState();
}

class _DummyCheckoutState extends State<DummyCheckout> {
  static const _ink = Color(0xFF0B1B3F);
  static const _blue = Color(0xFF2155E6);

  _Stage _stage = _Stage.choose;
  String _method = 'upi';
  String? _error;

  String get _orderId => widget.order['order_id'];
  int get _amount => (widget.order['amount'] as num).toInt();

  Future<void> _pay({required bool succeed}) async {
    final wallet = context.read<WalletService>();
    final i18n = context.read<I18n>();
    setState(() => _stage = _Stage.processing);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    try {
      final p = await wallet.dummyCharge(_orderId, succeed: succeed);
      await wallet.verify(_orderId, p['payment_id'], p['signature']);
      if (!mounted) return;
      setState(() => _stage = _Stage.success);
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.failed;
        _error = i18n.error(e);
      });
    }
  }

  Future<void> _close() async {
    if (_stage == _Stage.processing) return;
    if (_stage != _Stage.success) {
      await context.read<WalletService>().cancel(_orderId);
    }
    if (mounted) Navigator.pop(context, _stage == _Stage.success);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.read<WalletService>();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF3F5FA),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                children: [
                  _header(i18n),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: switch (_stage) {
                        _Stage.choose => _choose(i18n, wallet),
                        _Stage.processing => _status(
                          key: const ValueKey('p'),
                          child: const SizedBox(
                            width: 56,
                            height: 56,
                            child: CircularProgressIndicator(
                              strokeWidth: 5,
                              color: _blue,
                            ),
                          ),
                          title: i18n.t('processing_payment'),
                        ),
                        _Stage.success => _status(
                          key: const ValueKey('s'),
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0, end: 1),
                            duration: const Duration(milliseconds: 500),
                            curve: Curves.elasticOut,
                            builder: (_, v, child) =>
                                Transform.scale(scale: v, child: child),
                            child: const CircleAvatar(
                              radius: 40,
                              backgroundColor: Color(0xFF12B76A),
                              child: Icon(
                                Icons.check_rounded,
                                color: Colors.white,
                                size: 48,
                              ),
                            ),
                          ),
                          title: i18n.t('payment_success'),
                          subtitle: wallet.format(_amount),
                        ),
                        _Stage.failed => _status(
                          key: const ValueKey('f'),
                          child: const CircleAvatar(
                            radius: 40,
                            backgroundColor: Color(0xFFE5484D),
                            child: Icon(
                              Icons.close_rounded,
                              color: Colors.white,
                              size: 48,
                            ),
                          ),
                          title: i18n.t('payment_failed'),
                          subtitle: _error == i18n.t('payment_failed')
                              ? null
                              : _error,
                          action: FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: _blue,
                              minimumSize: const Size(200, 50),
                            ),
                            onPressed: _close,
                            child: Text(i18n.t('cancel')),
                          ),
                        ),
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(I18n i18n) => Container(
    padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
    color: _ink,
    child: Row(
      children: [
        IconButton(
          onPressed: _close,
          icon: const Icon(Icons.close_rounded, color: Colors.white),
          tooltip: i18n.t('cancel'),
        ),
        const Icon(Icons.shield_rounded, color: Color(0xFF7CA4FF), size: 22),
        const SizedBox(width: 6),
        const Text(
          'DummyPay',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 18,
          ),
        ),
        const Spacer(),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xFFFFB020),
            borderRadius: BorderRadius.circular(6),
          ),
          child: const Text(
            'TEST MODE',
            style: TextStyle(
              color: _ink,
              fontWeight: FontWeight.w800,
              fontSize: 11,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _choose(I18n i18n, WalletService wallet) => ListView(
    key: const ValueKey('c'),
    padding: const EdgeInsets.all(16),
    children: [
      Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFFF5F8F), Color(0xFF7C4DFF)],
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.graphic_eq_rounded, color: Colors.white),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                i18n.t('paying_to'),
                style: const TextStyle(color: _ink, fontSize: 15),
              ),
            ),
            Text(
              wallet.format(_amount),
              style: const TextStyle(
                color: _ink,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 20),
      Text(
        i18n.t('payment_method'),
        style: const TextStyle(
          color: Color(0xFF5B6478),
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 8),
      Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
        ),
        child: RadioGroup<String>(
          groupValue: _method,
          onChanged: (v) => setState(() => _method = v!),
          child: Column(
            children: [
              for (final (id, icon) in [
                ('upi', Icons.qr_code_2_rounded),
                ('card', Icons.credit_card_rounded),
                ('netbanking', Icons.account_balance_rounded),
              ])
                RadioListTile<String>(
                  value: id,
                  activeColor: _blue,
                  secondary: Icon(icon, color: _ink),
                  title: Text(
                    i18n.t('method_$id'),
                    style: const TextStyle(color: _ink),
                  ),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 24),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: _blue,
          minimumSize: const Size.fromHeight(54),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: () => _pay(succeed: true),
        child: Text(
          i18n.t('pay_amount', {'amount': wallet.formatRupees(_amount)}),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      const SizedBox(height: 8),
      TextButton(
        onPressed: () => _pay(succeed: false),
        child: Text(
          i18n.t('simulate_failure'),
          style: const TextStyle(color: Color(0xFF5B6478)),
        ),
      ),
      const SizedBox(height: 12),
      Text(
        i18n.t('test_mode_banner'),
        textAlign: TextAlign.center,
        style: const TextStyle(color: Color(0xFF8A93A6), fontSize: 12),
      ),
    ],
  );

  Widget _status({
    required Key key,
    required Widget child,
    required String title,
    String? subtitle,
    Widget? action,
  }) => Center(
    key: key,
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          child,
          const SizedBox(height: 20),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: _ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF5B6478), fontSize: 15),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 24), action],
        ],
      ),
    ),
  );
}

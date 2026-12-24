import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'realtime.dart';

/// One gift from the server's catalog. Its name is the i18n key `gift_<id>`.
class GiftItem {
  const GiftItem(this.id, this.emoji, this.price);
  final String id;
  final String emoji;
  final int price; // paise

  factory GiftItem.fromJson(Map<String, dynamic> j) =>
      GiftItem(j['id'], j['emoji'], (j['price'] as num).toInt());
}

/// One withdrawal from the earnings wallet.
class Payout {
  Payout(this.json);
  final Map<String, dynamic> json;
  int get id => (json['id'] as num).toInt();
  int get amount => (json['amount'] as num).toInt();

  /// requested, processing, paid, failed or cancelled.
  String get status => json['status'] ?? '';
  String get upi => json['upi_id'] ?? '';
  String get reference => json['reference'] ?? '';
  String get note => json['note'] ?? '';
  DateTime? get requestedAt =>
      DateTime.tryParse(json['requested_at'] ?? '')?.toLocal();

  /// Still up to the person who asked: nobody has started on it.
  bool get cancellable => status == 'requested';
}

/// The two wallets (deposit: money added, pays for everything; earnings:
/// what others paid, withdraw only), top-ups through the payment gateway,
/// withdrawals, and the gift catalog.
class WalletService extends ChangeNotifier {
  WalletService(this._api, Realtime rt) {
    _sub = rt.messages.listen(_onMessage);
  }

  final Api _api;
  late final StreamSubscription _sub;

  bool loaded = false;

  /// The last load failed before anything was loaded (so stop waiting on it).
  bool loadFailed = false;
  bool enabled = false;
  bool testMode = false;
  bool giftsEnabled = false;

  /// Share of a gift's price the platform keeps (basis points).
  int platformCutBps = 0;

  /// The deposit wallet: money added, spent on calls, gifts and paid media.
  int balance = 0;

  /// The earnings wallet: what others paid me, minus the cut. Withdraw only.
  int earnings = 0;

  /// Withdrawals: on, the smallest one, and mine (newest first).
  bool payoutsEnabled = false;
  int minPayout = 0;
  List<Payout> payouts = [];

  /// The UPI id of my last withdrawal, to fill in the next one.
  String get lastUpi => payouts.firstOrNull?.upi ?? '';
  String currency = 'INR';

  /// Amounts are paise on the server; people see coins (2 to a rupee).
  int paisePerCoin = 50;

  /// "20 coins" in the app's language: set at start-up from I18n.
  String Function(String number, int count) coinLabel = (n, c) =>
      c == 1 ? '1 coin' : '$n coins';
  List<int> topupAmounts = [];
  int minTopup = 0, maxTopup = 0;
  List<GiftItem> gifts = [];
  List<Map<String, dynamic>> history = [];

  /// Paid talk: the per-minute rates people can pick, and the platform's cut.
  bool talkEnabled = false;
  List<int> talkRates = [];
  List<int> videoRates = [];
  int talkCutBps = 0;

  /// What the person called gets of a rate, after the platform's cut.
  int talkNet(int rate) => rate - rate * talkCutBps ~/ 10000;

  /// Paid chat media: the prices people can put on a photo, video or voice
  /// note, and the platform's cut of each unlock.
  bool mediaEnabled = false;
  List<int> mediaPrices = [];
  int mediaCutBps = 0;

  /// What the sender gets when a friend pays price to open their media.
  int mediaNet(int price) => price - price * mediaCutBps ~/ 10000;

  Future<void> refresh() async {
    final Map<String, dynamic> d;
    try {
      d = await _api.get('/v1/wallet') as Map<String, dynamic>;
    } catch (_) {
      if (!loaded) {
        loadFailed = true;
        notifyListeners();
      }
      rethrow;
    }
    loadFailed = false;
    enabled = d['enabled'] == true;
    testMode = d['test_mode'] == true;
    giftsEnabled = d['gifts_enabled'] == true;
    platformCutBps = (d['platform_cut_bps'] as num?)?.toInt() ?? 0;
    balance = (d['balance'] as num).toInt();
    earnings = (d['earnings'] as num?)?.toInt() ?? 0;
    final po = Map<String, dynamic>.from(d['payouts'] ?? const {});
    payoutsEnabled = po['enabled'] == true;
    minPayout = (po['min_amount'] as num?)?.toInt() ?? 0;
    payouts = [
      for (final p in po['list'] ?? const [])
        Payout(Map<String, dynamic>.from(p)),
    ];
    currency = d['currency'] ?? 'INR';
    paisePerCoin = (d['paise_per_coin'] as num?)?.toInt() ?? 50;
    topupAmounts = [
      for (final a in d['topup_amounts'] ?? const []) (a as num).toInt(),
    ];
    minTopup = (d['min_topup'] as num?)?.toInt() ?? 0;
    maxTopup = (d['max_topup'] as num?)?.toInt() ?? 0;
    gifts = [
      for (final g in d['gifts'] ?? const [])
        GiftItem.fromJson(Map<String, dynamic>.from(g)),
    ];
    history = [
      for (final e in d['history'] ?? const []) Map<String, dynamic>.from(e),
    ];
    final t = Map<String, dynamic>.from(d['talk'] ?? const {});
    talkEnabled = t['enabled'] == true;
    talkRates = [for (final r in t['rates'] ?? const []) (r as num).toInt()];
    videoRates = [
      for (final r in t['video_rates'] ?? const []) (r as num).toInt(),
    ];
    talkCutBps = (t['platform_cut_bps'] as num?)?.toInt() ?? 0;
    final m = Map<String, dynamic>.from(d['media'] ?? const {});
    mediaEnabled = m['enabled'] == true;
    mediaPrices = [for (final p in m['prices'] ?? const []) (p as num).toInt()];
    mediaCutBps = (m['platform_cut_bps'] as num?)?.toInt() ?? 0;
    loaded = true;
    notifyListeners();
  }

  GiftItem? gift(String id) {
    for (final g in gifts) {
      if (g.id == id) return g;
    }
    return null;
  }

  /// Whole coins in [paise] (part of a coin is dropped).
  int coins(int paise) => paise ~/ paisePerCoin;

  /// "1,000": the number of coins, grouped.
  String coinNumber(int paise) => _group(coins(paise).abs());

  static String _group(int n) => n.toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+$)'),
    (m) => '${m[1]},',
  );

  /// "200 coins": how every price and balance is shown.
  String format(int paise) {
    final n = coins(paise);
    final label = coinLabel(_group(n.abs()), n.abs());
    return n < 0 ? '-$label' : label;
  }

  /// "₹499" or "₹12.50": only where real money moves (buying coins,
  /// withdrawing).
  String formatRupees(int paise) {
    final sym = currency == 'INR' ? '₹' : '$currency ';
    final neg = paise < 0 ? '-' : '';
    final v = paise.abs();
    final rupees = v ~/ 100, rest = v % 100;
    final whole = rupees.toString().replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+$)'),
      (m) => '${m[1]},',
    );
    return rest == 0
        ? '$neg$sym$whole'
        : '$neg$sym$whole.${rest.toString().padLeft(2, '0')}';
  }

  // ---- payment gateway (order -> checkout -> verify)

  Future<Map<String, dynamic>> createOrder(int amount) async =>
      Map<String, dynamic>.from(
        await _api.post('/v1/wallet/orders', {'amount': amount}),
      );

  /// The dummy provider's "user paid" step. Throws ApiException
  /// (payment_failed) for a simulated failure.
  Future<Map<String, dynamic>> dummyCharge(
    String orderId, {
    required bool succeed,
  }) async => Map<String, dynamic>.from(
    await _api.post('/v1/payments/dummy/charge', {
      'order_id': orderId,
      'outcome': succeed ? 'success' : 'failure',
    }),
  );

  /// Server-side signature check; credits the wallet (once).
  Future<void> verify(String orderId, String paymentId, String sig) async {
    final d = await _api.post('/v1/wallet/orders/$orderId/verify', {
      'payment_id': paymentId,
      'signature': sig,
    });
    balance = (d['balance'] as num).toInt();
    notifyListeners();
    unawaited(refresh().catchError((_) {}));
  }

  Future<void> cancel(String orderId) async {
    try {
      await _api.post('/v1/wallet/orders/$orderId/cancel');
    } catch (_) {}
  }

  // ---- withdrawals

  /// Withdraws amount from the earnings wallet to a UPI id: held at once,
  /// paid out soon. Throws ApiException (bad_upi_id, bad_amount,
  /// insufficient_earnings, ...).
  Future<void> withdraw(int amount, String upi) async {
    final d = await _api.post('/v1/wallet/payouts', {
      'amount': amount,
      'upi_id': upi,
    });
    earnings = (d['earnings'] as num).toInt();
    payouts = [Payout(Map<String, dynamic>.from(d['payout'])), ...payouts];
    notifyListeners();
    unawaited(refresh().catchError((_) {}));
  }

  /// Takes back a withdrawal nobody has started on; the money returns.
  Future<void> cancelPayout(int id) async {
    final d = await _api.post('/v1/wallet/payouts/$id/cancel');
    earnings = (d['earnings'] as num).toInt();
    notifyListeners();
    await refresh();
  }

  void _onMessage(Map<String, dynamic> m) {
    switch (m['type']) {
      case 'gift.sent':
        balance = (m['balance'] as num).toInt();
        notifyListeners();
      case 'call.billing':
        if (m['balance'] != null) {
          balance = (m['balance'] as num).toInt();
          notifyListeners();
        }
      case 'call.ended':
        if (m['gifts_earned'] != null ||
            m['gifts_spent'] != null ||
            m['talk_minutes'] != null) {
          unawaited(refresh().catchError((_) {}));
        }
    }
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

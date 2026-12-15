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

/// Wallet balance, top-ups through the payment gateway, and the gift catalog.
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
  int balance = 0;
  String currency = 'INR';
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
    currency = d['currency'] ?? 'INR';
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

  /// "₹499" or "₹12.50".
  String format(int paise) {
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

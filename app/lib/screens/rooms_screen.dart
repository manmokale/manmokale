import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/rooms.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/confirm.dart';
import '../widgets/fancy.dart';
import '../widgets/price_picker.dart';
import '../widgets/top_bar.dart';
import 'room_screen.dart';
import 'wallet_screen.dart';

/// The Rooms tab: live audio rooms to join, and starting one.
class RoomsScreen extends StatefulWidget {
  const RoomsScreen({super.key});

  @override
  State<RoomsScreen> createState() => _RoomsScreenState();
}

class _RoomsScreenState extends State<RoomsScreen> {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refresh();
    // Rooms come and go: keep the list fresh while it's open.
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      await context.read<RoomsService>().refresh();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final rooms = context.watch<RoomsService>();
    final text = Theme.of(context).textTheme;
    final list = rooms.rooms;
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          i18n.t('rooms_title'),
          style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          i18n.t('rooms_hint'),
          style: text.bodyMedium?.copyWith(color: AppColors.muted),
        ),
      ],
    );
    final start = GradientButton(
      label: i18n.t('start_room'),
      icon: Icons.podcasts_rounded,
      height: 50,
      onPressed: () => startRoom(context),
    );
    // Phones: the button on its own line under the heading. Wider: side by
    // side, unless the button would leave the heading too little room.
    final header = rooms.disabled
        ? title
        : LayoutBuilder(
            builder: (context, c) {
              final label = TextPainter(
                text: TextSpan(
                  text: i18n.t('start_room'),
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
              )..layout();
              // Padding, icon and gap around the label.
              final button = label.width + 20 + 24 + 10 + 20 + 2;
              if (MediaQuery.sizeOf(context).width < 600 ||
                  c.maxWidth - button - 16 < 150) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [title, const SizedBox(height: 16), start],
                );
              }
              return Row(
                children: [
                  Expanded(child: title),
                  const SizedBox(width: 16),
                  SizedBox(width: button, child: start),
                ],
              );
            },
          );
    return RefreshIndicator(
      onRefresh: _refresh,
      // Same width as the top bar, so the edges line up.
      child: Frame(
        padding: EdgeInsets.zero,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          children: [
            header,
            const SizedBox(height: 20),
            if (rooms.inRoom)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _ReturnBanner(room: rooms.current!),
              ),
            // Asked to join an approval room: waiting for the host.
            if (rooms.waitingFor != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: GlassCard(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.4),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          i18n.t('room_request_sent'),
                          style: text.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: rooms.cancelRequest,
                        child: Text(i18n.t('cancel')),
                      ),
                    ],
                  ),
                ),
              ),
            if (list == null)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (rooms.disabled || list.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Column(
                  children: [
                    const Icon(
                      Icons.podcasts_rounded,
                      size: 48,
                      color: AppColors.muted,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      i18n.t(rooms.disabled ? 'rooms_disabled' : 'rooms_empty'),
                      textAlign: TextAlign.center,
                      style: text.bodyLarge?.copyWith(color: AppColors.muted),
                    ),
                  ],
                ),
              )
            else
              for (final r in list)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _RoomCard(room: r, onTap: () => openRoom(context, r)),
                ),
          ],
        ),
      ),
    );
  }
}

/// "Free", "20 coins to join" or "10 coins/min".
String feeLabel(I18n i18n, WalletService w, String kind, int fee) =>
    switch (kind) {
      'once' => i18n.t('room_fee_once', {'amount': w.format(fee)}),
      'minute' => i18n.t('room_fee_minute', {'amount': w.format(fee)}),
      _ => i18n.t('room_free'),
    };

/// Opens a room: back to it if I'm in it; otherwise asks before paying and
/// joins.
Future<void> openRoom(BuildContext context, RoomInfo r) async {
  final i18n = context.read<I18n>();
  final rooms = context.read<RoomsService>();
  final wallet = context.read<WalletService>();
  final messenger = ScaffoldMessenger.of(context);
  final nav = Navigator.of(context);
  if (rooms.current?.id == r.id) {
    nav.push(MaterialPageRoute(builder: (_) => const RoomScreen()));
    return;
  }
  if (context.read<CallService>().busy) {
    messenger.showSnackBar(SnackBar(content: Text(i18n.t('room_in_call'))));
    return;
  }
  // An approval room I may not be let into yet: ask (any fee is paid once
  // I'm let in). The server knows if I was approved before and lets me
  // straight in then.
  final ask = r.needsApproval && r.host.id != context.read<Session>().me?.id;
  if (r.fee > 0) {
    if (wallet.loaded && wallet.balance < r.fee) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(i18n.t('room_insufficient')),
          action: SnackBarAction(
            label: i18n.t('add_money'),
            onPressed: () => nav.push(
              MaterialPageRoute(builder: (_) => const WalletScreen()),
            ),
          ),
        ),
      );
      return;
    }
    final amount = wallet.format(r.fee);
    final feeText = i18n.t(
      r.feeKind == 'minute'
          ? 'room_join_minute_confirm'
          : 'room_join_once_confirm',
      {'amount': amount, 'title': r.title},
    );
    final ok = await confirm(
      context,
      ask
          ? '${i18n.t('room_request_confirm', {'title': r.title})}\n\n$feeText'
          : feeText,
      action: ask
          ? i18n.t('room_ask')
          : r.feeKind == 'minute'
          ? i18n.t('room_join')
          : i18n.t('media_unlock_pay', {'amount': amount}),
      keepKey: 'cancel',
    );
    if (!ok) return;
  } else if (ask) {
    final ok = await confirm(
      context,
      i18n.t('room_request_confirm', {'title': r.title}),
      action: i18n.t('room_ask'),
      keepKey: 'cancel',
    );
    if (!ok) return;
  }
  try {
    final paid = await rooms.join(r.id, r.fee);
    if (rooms.waitingFor?.id == r.id) {
      messenger.showSnackBar(
        SnackBar(content: Text(i18n.t('room_request_sent'))),
      );
      return;
    }
    if (paid != null) wallet.refresh().catchError((_) {});
    nav.push(MaterialPageRoute(builder: (_) => const RoomScreen()));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    rooms.refresh().catchError((_) {});
  }
}

/// Asks for a name and the entry fee, then starts the room and opens it.
Future<void> startRoom(BuildContext context) async {
  final i18n = context.read<I18n>();
  final messenger = ScaffoldMessenger.of(context);
  final nav = Navigator.of(context);
  if (context.read<CallService>().busy) {
    messenger.showSnackBar(SnackBar(content: Text(i18n.t('room_in_call'))));
    return;
  }
  final started = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const _StartSheet(),
  );
  if (started == true) {
    nav.push(MaterialPageRoute(builder: (_) => const RoomScreen()));
  }
}

class _StartSheet extends StatefulWidget {
  const _StartSheet();

  @override
  State<_StartSheet> createState() => _StartSheetState();
}

class _StartSheetState extends State<_StartSheet> {
  final _title = TextEditingController();
  String _kind = 'free';
  int _fee = 0;
  String _access = 'open';
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  List<int> _prices(WalletService w) => switch (_kind) {
    'once' => w.mediaPrices,
    'minute' => w.talkRates,
    _ => const [],
  };

  Future<void> _start() async {
    final i18n = context.read<I18n>();
    final nav = Navigator.of(context);
    if (_title.text.trim().isEmpty) {
      setState(() => _error = i18n.t('bad_title'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<RoomsService>().create(
        _title.text.trim(),
        _kind,
        _kind == 'free' ? 0 : _fee,
        access: _access,
      );
      nav.pop(true);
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
    final prices = _prices(wallet);
    final paidOn = wallet.enabled;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      i18n.t('start_room'),
                      style: text.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _title,
                      autofocus: true,
                      maxLength: 80,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        labelText: i18n.t('room_title_label'),
                        hintText: i18n.t('room_title_hint'),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      i18n.t('room_access'),
                      style: text.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final (k, label, icon) in [
                          ('open', 'room_access_open', Icons.public_rounded),
                          (
                            'approval',
                            'room_access_approval',
                            Icons.lock_rounded,
                          ),
                        ])
                          ChoiceChip(
                            avatar: Icon(icon, size: 18),
                            label: Text(i18n.t(label)),
                            selected: _access == k,
                            onSelected: (_) => setState(() => _access = k),
                          ),
                      ],
                    ),
                    if (_access == 'approval')
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          i18n.t('room_access_hint'),
                          style: text.bodySmall?.copyWith(
                            color: AppColors.muted,
                          ),
                        ),
                      ),
                    if (paidOn) ...[
                      const SizedBox(height: 16),
                      Text(
                        i18n.t('room_entry'),
                        style: text.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final (k, label) in [
                            ('free', 'room_free'),
                            ('once', 'room_once'),
                            ('minute', 'room_minute'),
                          ])
                            if (k == 'free' ||
                                (k == 'once' &&
                                    wallet.mediaPrices.isNotEmpty) ||
                                (k == 'minute' && wallet.talkRates.isNotEmpty))
                              ChoiceChip(
                                label: Text(i18n.t(label)),
                                selected: _kind == k,
                                onSelected: (_) => setState(() {
                                  _kind = k;
                                  final p = _prices(wallet);
                                  _fee = p.isEmpty ? 0 : p.first;
                                }),
                              ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (prices.isNotEmpty)
                PricePicker(
                  title: _kind == 'minute'
                      ? i18n.t('room_minute')
                      : i18n.t('room_once'),
                  freeLabel: i18n.t('room_free'),
                  prices: prices,
                  showFree: false,
                  lock: false,
                  format: (p) => _kind == 'minute'
                      ? i18n.t('room_fee_minute', {'amount': wallet.format(p)})
                      : wallet.format(p),
                  value: _fee,
                  hint: i18n.t(
                    _kind == 'minute' ? 'room_minute_hint' : 'room_once_hint',
                    {'net': wallet.format(wallet.talkNet(_fee))},
                  ),
                  onChanged: (p) => setState(() => _fee = p),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppColors.rose),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                child: GradientButton(
                  label: i18n.t('room_start'),
                  icon: Icons.podcasts_rounded,
                  loading: _busy,
                  onPressed: _busy ? null : _start,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One live room in the list: its name, host, who's speaking, how many are
/// in it, and the entry fee.
class _RoomCard extends StatelessWidget {
  const _RoomCard({required this.room, required this.onTap});
  final RoomInfo room;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final text = Theme.of(context).textTheme;
    final speakers = room.speakers;
    return GlassCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.rose,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'LIVE',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (room.needsApproval) ...[
                    _Badge(
                      icon: Icons.lock_rounded,
                      label: i18n.t('room_approval_badge'),
                      color: AppColors.violet,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (room.full) ...[
                    _Badge(
                      label: i18n.t('room_full_badge'),
                      color: AppColors.muted,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      room.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  SizedBox(
                    height: 36,
                    width: 36.0 + 22 * (speakers.length - 1).clamp(0, 3),
                    child: Stack(
                      children: [
                        for (var i = 0; i < speakers.length && i < 4; i++)
                          Positioned(
                            left: i * 22.0,
                            child: Container(
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.white,
                              ),
                              padding: const EdgeInsets.all(2),
                              child: GradientAvatar(
                                name: speakers[i].name,
                                size: 32,
                                imageUrl: speakers[i].avatarUrl,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      room.host.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium?.copyWith(color: AppColors.muted),
                    ),
                  ),
                  const Icon(
                    Icons.headphones_rounded,
                    size: 16,
                    color: AppColors.muted,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${room.count}/${room.max}',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.muted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  if (room.fee > 0) ...[
                    const CoinIcon(size: 16),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    feeLabel(i18n, wallet, room.feeKind, room.fee),
                    style: TextStyle(
                      color: room.fee > 0
                          ? const Color(0xFFB27200)
                          : const Color(0xFF12A37A),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown above the list while I'm in a room: back to it.
class _ReturnBanner extends StatelessWidget {
  const _ReturnBanner({required this.room});
  final RoomInfo room;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    return Material(
      color: AppColors.violet.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(16),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        leading: const Icon(Icons.graphic_eq_rounded, color: AppColors.violet),
        title: Text(
          room.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(i18n.t('room_return')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const RoomScreen())),
      ),
    );
  }
}

/// A small label on a room card ("Approval", "Full").
class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color, this.icon});
  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
        ],
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );
}

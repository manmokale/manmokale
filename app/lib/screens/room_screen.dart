import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/rooms.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/confirm.dart';
import '../widgets/fancy.dart';
import '../widgets/gift_sheet.dart';
import '../widgets/reactions.dart';
import '../widgets/top_bar.dart' show kFrameWidth;
import 'rooms_screen.dart' show feeLabel;
import 'wallet_screen.dart';

/// Inside the room I'm in. Speaker view puts only whoever is talking on
/// screen (their camera, else their photo); grid view shows everyone who can
/// talk. Live chat runs over the stage (beside it on desktop); emojis and
/// gifts float up. Everyone in the room is in a list behind the people count,
/// where the host and co-hosts let people speak, move them back or remove
/// them, and the host names co-hosts. Anyone can share the room's link.
class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key});

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  late final RoomsService _rooms = context.read<RoomsService>();
  String _lastRole = '';
  StreamSubscription<RoomGift>? _giftSub;

  /// Phones: the emoji bar is open.
  bool _emojis = false;

  @override
  void initState() {
    super.initState();
    _lastRole = _rooms.role;
    _rooms.addListener(_changed);
    _giftSub = _rooms.gifts.listen(_giftBanner);
  }

  @override
  void dispose() {
    _rooms.removeListener(_changed);
    _giftSub?.cancel();
    super.dispose();
  }

  /// Says who sent what to whom.
  void _giftBanner(RoomGift g) {
    if (!mounted) return;
    final i18n = context.read<I18n>();
    final me = context.read<Session>().me!.id;
    final gift = '${i18n.t('gift_${g.gift.id}')} ${g.gift.emoji}';
    final text = g.fromId == me
        ? i18n.t('room_gift_mine', {'to': g.toName, 'gift': gift})
        : g.toId == me
        ? i18n.t('room_gift_got', {'from': g.fromName, 'gift': gift})
        : i18n.t('room_gift_banner', {
            'from': g.fromName,
            'to': g.toName,
            'gift': gift,
          });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Sends a gift: to [to], or to someone speaking I pick (straight to them
  /// when there's only one).
  Future<void> _gift([RoomPerson? to]) async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final session = context.read<Session>();
    final messenger = ScaffoldMessenger.of(context);
    final me = session.me!;
    if (to == null) {
      final speakers = (_rooms.current?.members ?? const <RoomPerson>[])
          .where((p) => p.canSpeak && p.id != me.id)
          .toList();
      if (speakers.isEmpty) {
        messenger.showSnackBar(SnackBar(content: Text(i18n.t('gift_target'))));
        return;
      }
      to = speakers.length == 1 ? speakers.first : await _pickSpeaker(speakers);
      if (to == null || !mounted) return;
    }
    final id = await showGiftSheet(context);
    if (id == null || !mounted) return;
    final g = wallet.gift(id);
    if (g != null && wallet.balance < g.price) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(i18n.t('gift_insufficient_balance')),
          action: SnackBarAction(
            label: i18n.t('add_money'),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const WalletScreen())),
          ),
        ),
      );
      return;
    }
    final target = to;
    await _run(() async {
      await _rooms.sendGift(target, id, me.id, me.displayName);
      await wallet.refresh();
    });
  }

  /// Everyone with a hand up, in order; hosts can invite a listener to
  /// speak right from the list. Tap someone for everything else.
  Future<void> _hands(String me) async {
    final i18n = context.read<I18n>();
    final pick = await showModalBottomSheet<RoomPerson>(
      context: context,
      backgroundColor: AppColors.night,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => Consumer<RoomsService>(
        builder: (ctx, rooms, _) {
          final up = (rooms.current?.members ?? const <RoomPerson>[])
              .where((p) => p.handRaised)
              .toList();
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.6,
              ),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: Text(
                      '${i18n.t('room_hands')} · ${up.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                      ),
                    ),
                  ),
                  if (up.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        i18n.t('room_hands_none'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white54),
                      ),
                    ),
                  for (final p in up)
                    ListTile(
                      leading: GradientAvatar(
                        name: p.name,
                        size: 40,
                        imageUrl: p.avatarUrl,
                      ),
                      title: Text(
                        p.id == me ? '${p.name} •' : p.name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        i18n.t(switch (p.role) {
                          'host' => 'room_host',
                          'cohost' => 'room_cohost',
                          'speaker' => 'room_speakers',
                          _ => 'room_listeners',
                        }),
                        style: const TextStyle(color: Colors.white54),
                      ),
                      trailing: rooms.isManager && p.id != me
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Let a listener talk.
                                if (p.role == 'listener')
                                  _ActionIcon(
                                    icon: Icons.mic_rounded,
                                    color: AppColors.mint,
                                    tooltip: i18n.t('room_allow_talk'),
                                    onTap: () => _run(
                                      () => rooms.setRole(p.id, 'speaker'),
                                    ),
                                  ),
                                // Turn the hand down.
                                _ActionIcon(
                                  icon: Icons.close_rounded,
                                  color: Colors.white70,
                                  tooltip: i18n.t('room_reject'),
                                  onTap: () =>
                                      _run(() => rooms.lowerHand(p.id)),
                                ),
                                // Out of the room (not the host; a co-host only
                                // by the host).
                                if (!p.isHost &&
                                    (rooms.role == 'host' || !p.isCohost))
                                  _ActionIcon(
                                    icon: Icons.person_remove_rounded,
                                    color: AppColors.rose,
                                    tooltip: i18n.t('room_kick'),
                                    onTap: () => _kick(p),
                                  ),
                              ],
                            )
                          : const Text('✋', style: TextStyle(fontSize: 20)),
                      onTap: () => Navigator.pop(ctx, p),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (pick != null && mounted) await _personMenu(pick, me);
  }

  /// Who has sent gifts here, the most generous first.
  Future<void> _gifters() async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final me = context.read<Session>().me!.id;
    final list = _rooms.gifters();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.night,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.75,
          ),
          child: FutureBuilder<List<RoomGifter>>(
            future: list,
            builder: (ctx, snap) {
              final gs = snap.data;
              return ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            i18n.t('room_gifters'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 18,
                            ),
                          ),
                        ),
                        const CoinIcon(size: 18),
                        const SizedBox(width: 4),
                        Text(
                          wallet.format(_rooms.current?.giftsTotal ?? 0),
                          style: const TextStyle(
                            color: Color(0xFFFFC94D),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (gs == null)
                    const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (gs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        i18n.t('room_gifts_none'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white54),
                      ),
                    )
                  else
                    for (final (i, g) in gs.indexed)
                      ListTile(
                        leading: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 28,
                              child: Text(
                                i < 3 ? ['🥇', '🥈', '🥉'][i] : '${i + 1}',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: i < 3 ? 20 : 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            GradientAvatar(
                              name: g.name,
                              size: 40,
                              imageUrl: g.avatarUrl,
                            ),
                          ],
                        ),
                        title: Text(
                          g.id == me ? '${g.name} •' : g.name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          i18n.t('room_gift_count', {'n': '${g.count}'}),
                          style: const TextStyle(color: Colors.white54),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CoinIcon(size: 16),
                            const SizedBox(width: 4),
                            Text(
                              wallet.format(g.total),
                              style: const TextStyle(
                                color: Color(0xFFFFC94D),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Everyone in the room, by role, in a sheet; tap someone for what I can
  /// do.
  Future<void> _people(String me) async {
    final i18n = context.read<I18n>();
    final pick = await showModalBottomSheet<RoomPerson>(
      context: context,
      backgroundColor: AppColors.night,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => Consumer<RoomsService>(
        builder: (ctx, rooms, _) {
          final all = rooms.current?.members ?? const <RoomPerson>[];
          final asking = rooms.isManager
              ? rooms.current?.requests ?? const <RoomPerson>[]
              : const <RoomPerson>[];
          final groups = [
            ('room_host', all.where((p) => p.isHost)),
            ('room_cohost', all.where((p) => p.isCohost)),
            ('room_speakers', all.where((p) => p.role == 'speaker')),
            ('room_listeners', all.where((p) => p.role == 'listener')),
          ];
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.75,
              ),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: Text(
                      '${i18n.t('room_people')} · ${all.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                      ),
                    ),
                  ),
                  // Asking to join (an approval room): first, to approve.
                  if (asking.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                      child: _SectionTitle(
                        '${i18n.t('room_requests')} · ${asking.length}',
                      ),
                    ),
                    for (final p in asking)
                      ListTile(
                        leading: GradientAvatar(
                          name: p.name,
                          size: 40,
                          imageUrl: p.avatarUrl,
                        ),
                        title: Text(
                          p.name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.mint,
                                foregroundColor: AppColors.night,
                                minimumSize: const Size(0, 36),
                              ),
                              onPressed: () =>
                                  _run(() => rooms.answerRequest(p.id, true)),
                              child: Text(i18n.t('room_approve')),
                            ),
                            _ActionIcon(
                              icon: Icons.close_rounded,
                              color: Colors.white70,
                              tooltip: i18n.t('room_reject'),
                              onTap: () =>
                                  _run(() => rooms.answerRequest(p.id, false)),
                            ),
                          ],
                        ),
                      ),
                  ],
                  for (final (label, people) in groups)
                    if (people.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                        child: _SectionTitle(
                          '${i18n.t(label)} · ${people.length}',
                        ),
                      ),
                      for (final p in people)
                        ListTile(
                          leading: GradientAvatar(
                            name: p.name,
                            size: 40,
                            imageUrl: p.avatarUrl,
                          ),
                          title: Text(
                            p.id == me ? '${p.name} •' : p.name,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          trailing: p.handRaised
                              ? const Text('✋', style: TextStyle(fontSize: 20))
                              : rooms.speaking.contains(p.id)
                              ? const Icon(
                                  Icons.graphic_eq_rounded,
                                  color: AppColors.mint,
                                )
                              : null,
                          onTap: () => Navigator.pop(ctx, p),
                        ),
                    ],
                ],
              ),
            ),
          );
        },
      ),
    );
    if (pick != null && mounted) await _personMenu(pick, me);
  }

  Future<RoomPerson?> _pickSpeaker(List<RoomPerson> people) {
    final i18n = context.read<I18n>();
    return showModalBottomSheet<RoomPerson>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                i18n.t('room_gift_to'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final p in people)
                    ListTile(
                      leading: GradientAvatar(
                        name: p.name,
                        size: 40,
                        imageUrl: p.avatarUrl,
                      ),
                      title: Text(
                        p.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: p.isManager
                          ? Text(i18n.t(p.isHost ? 'room_host' : 'room_cohost'))
                          : null,
                      onTap: () => Navigator.pop(ctx, p),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Out of the room (ended, removed, connection): close with the reason.
  /// Made a speaker: say so.
  void _changed() {
    if (!mounted) return;
    final i18n = context.read<I18n>();
    if (!_rooms.inRoom) {
      final why = _rooms.exitReason;
      _rooms.exitReason = null;
      if (why != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(i18n.t('room_exit_$why'))));
      }
      if (why == 'no_money') context.read<WalletService>().refresh();
      Navigator.of(context).maybePop();
      return;
    }
    if (_rooms.role != _lastRole) {
      final note = switch (_rooms.role) {
        'speaker' => 'room_you_speak',
        'cohost' => 'room_you_cohost',
        _ => null,
      };
      if (note != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(i18n.t(note))));
      }
      _lastRole = _rooms.role;
    }
  }

  Future<void> _run(Future<void> Function() f) async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await f();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  Future<void> _leave(String me) async {
    final i18n = context.read<I18n>();
    if (_rooms.isManager) {
      // The room ends with its last host or co-host.
      final others =
          _rooms.current?.members.any((m) => m.isManager && m.id != me) ??
          false;
      if (!await confirm(
        context,
        i18n.t(others ? 'room_leave_keep_confirm' : 'room_leave_host_confirm'),
        action: i18n.t('room_leave'),
        keepKey: 'cancel',
      )) {
        return;
      }
    }
    await _rooms.leave();
  }

  Future<void> _share() async {
    final i18n = context.read<I18n>();
    final room = _rooms.current;
    if (room == null) return;
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(
      ClipboardData(
        text: i18n.t('room_share_text', {
          'title': room.title,
          'url': RoomsService.link(room.id),
        }),
      ),
    );
    messenger.showSnackBar(SnackBar(content: Text(i18n.t('room_link_copied'))));
  }

  Future<void> _end() async {
    final i18n = context.read<I18n>();
    if (!await confirm(
      context,
      i18n.t('room_end_confirm'),
      action: i18n.t('room_end'),
      keepKey: 'cancel',
    )) {
      return;
    }
    await _run(_rooms.end);
  }

  /// What I can do to someone in the room: the host and co-hosts move
  /// speakers and listeners and remove people; only the host names co-hosts
  /// or moves them. Myself: step down.
  Future<void> _personMenu(RoomPerson p, String me) async {
    final i18n = context.read<I18n>();
    final owner = _rooms.role == 'host';
    final self = p.id == me;
    // Whether I may move or remove them at all.
    final over =
        !self && !p.isHost && (owner || (_rooms.isManager && !p.isCohost));
    final options = <(String, IconData, String)>[
      if (!self && p.canSpeak)
        ('gift', Icons.card_giftcard_rounded, 'send_gift'),
      if (over && p.role == 'listener')
        ('speaker', Icons.mic_rounded, 'room_make_speaker'),
      if (owner && !self && !p.isHost && !p.isCohost)
        ('cohost', Icons.shield_rounded, 'room_make_cohost'),
      if (owner && !self && p.isCohost)
        ('speaker', Icons.remove_moderator_rounded, 'room_remove_cohost'),
      if (over && p.canSpeak)
        ('listener', Icons.mic_off_rounded, 'room_make_listener'),
      if (self && (p.role == 'speaker' || p.isCohost))
        ('step_down', Icons.mic_off_rounded, 'room_step_down'),
      if (over) ('kick', Icons.person_remove_rounded, 'room_kick'),
    ];
    if (options.isEmpty) return;
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: GradientAvatar(
                name: p.name,
                size: 40,
                imageUrl: p.avatarUrl,
              ),
              title: Text(
                p.name,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            const Divider(height: 1),
            for (final (v, icon, label) in options)
              ListTile(
                leading: Icon(
                  icon,
                  color: v == 'kick'
                      ? AppColors.rose
                      : v == 'gift'
                      ? const Color(0xFFFFB04D)
                      : AppColors.violet,
                ),
                title: Text(i18n.t(label)),
                onTap: () => Navigator.pop(ctx, v),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (pick == null || !mounted) return;
    switch (pick) {
      case 'speaker' || 'listener' || 'cohost':
        await _run(() => _rooms.setRole(p.id, pick));
      case 'gift':
        await _gift(p);
      case 'step_down':
        await _run(() => _rooms.setRole(me, 'listener'));
      case 'kick':
        await _kick(p);
    }
  }

  Future<void> _kick(RoomPerson p) async {
    final i18n = context.read<I18n>();
    if (await confirm(
      context,
      i18n.t('room_kick_confirm', {'name': p.name}),
      action: i18n.t('room_kick'),
      keepKey: 'cancel',
    )) {
      await _run(() => _rooms.kick(p.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final rooms = context.watch<RoomsService>();
    final wallet = context.watch<WalletService>();
    final session = context.read<Session>();
    final me = session.me!.id;
    final room = rooms.current;
    if (room == null) return const Scaffold(backgroundColor: AppColors.night);
    final members = room.members;
    final speakers = members.where((m) => m.canSpeak).toList();
    final mine = members.where((m) => m.id == me).firstOrNull;
    final text = Theme.of(context).textTheme;
    // Desktop and tablets: chat beside the stage, controls in a floating bar.
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final grid = rooms.layout == 'grid';

    final fee = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (room.fee > 0) ...[
          const CoinIcon(size: 16),
          const SizedBox(width: 4),
        ],
        Text(
          feeLabel(i18n, wallet, room.feeKind, room.fee),
          style: const TextStyle(
            color: Color(0xFFFFC94D),
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );

    // How many are in: tap for everyone.
    final people = Tooltip(
      message: i18n.t('room_people'),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _people(me),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.people_alt_rounded,
                size: 18,
                color: Colors.white,
              ),
              const SizedBox(width: 6),
              Text(
                '${members.length}/${room.max}',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              // Hosts: how many are asking to join.
              if (rooms.isManager && room.requests.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.rose,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '+${room.requests.length}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    // Gifts so far: the top gifters' faces and the total; tap for everyone.
    final top = room.topGifters;
    final gifts = Tooltip(
      message: i18n.t('room_gifters'),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: _gifters,
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
          decoration: BoxDecoration(
            color: const Color(0xFFFFC94D).withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (top.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(left: 4, right: 2),
                  child: Icon(
                    Icons.card_giftcard_rounded,
                    size: 18,
                    color: Color(0xFFFFC94D),
                  ),
                )
              else
                SizedBox(
                  width: 24.0 + (top.length - 1) * 14,
                  height: 24,
                  child: Stack(
                    children: [
                      for (final (i, p) in top.indexed)
                        Positioned(
                          left: i * 14.0,
                          child: Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: AppColors.night,
                                width: 1.5,
                              ),
                            ),
                            child: GradientAvatar(
                              name: p.name,
                              size: 21,
                              imageUrl: p.avatarUrl,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              const SizedBox(width: 6),
              const CoinIcon(size: 14),
              const SizedBox(width: 3),
              Text(
                wallet.coinNumber(room.giftsTotal),
                style: const TextStyle(
                  color: Color(0xFFFFC94D),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // Raised hands: how many, next to the people count; tap for the list.
    final handCount = members.where((m) => m.handRaised).length;
    final hands = handCount == 0
        ? null
        : Tooltip(
            message: i18n.t('room_hands'),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => _hands(me),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: AppColors.mint.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '✋ $handCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          );

    final notices = [
      if (rooms.connecting) const LinearProgressIndicator(minHeight: 2),
      if (rooms.needsTapForAudio)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: FilledButton.icon(
            onPressed: rooms.startAudio,
            icon: const Icon(Icons.volume_up_rounded),
            label: Text(i18n.t('room_tap_audio')),
          ),
        ),
    ];

    // The stage.
    final Widget stage;
    if (grid) {
      final videos = [
        for (final p in speakers)
          if (rooms.videoOf(p.id) case final t?) (p, t),
      ];
      final faces = speakers
          .where((p) => !videos.any((v) => v.$1.id == p.id))
          .toList();
      stage = ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, wide ? 16 : 120),
        children: [
          if (videos.isNotEmpty) ...[
            _VideoGrid(
              tiles: videos,
              wide: wide,
              speaking: rooms.speaking,
              me: me,
              onTap: (p) => _personMenu(p, me),
            ),
            if (faces.isNotEmpty) const SizedBox(height: 20),
          ],
          _Grid(
            size: wide ? 96 : 72,
            people: faces,
            speaking: rooms.speaking,
            me: me,
            onTap: (p) => _personMenu(p, me),
          ),
        ],
      );
    } else {
      final focus =
          speakers.where((p) => p.id == rooms.focusId).firstOrNull ??
          speakers.firstOrNull;
      stage = _Spotlight(
        person: focus,
        track: focus == null ? null : rooms.videoOf(focus.id),
        speaking: focus != null && rooms.speaking.contains(focus.id),
        mine: focus?.id == me,
        empty: i18n.t('room_nobody_speaking'),
        onTap: focus == null ? null : () => _personMenu(focus, me),
      );
    }

    final chatList = _ChatList(
      messages: rooms.chat,
      me: me,
      empty: i18n.t('room_chat_empty'),
      overlay: !wide,
    );
    final chatInput = _ChatInput(
      hint: i18n.t('room_chat_hint'),
      // Phones: emojis and gift sit in the field until typing starts.
      extras: wide
          ? const []
          : [
              IconButton(
                tooltip: i18n.t('room_emojis'),
                iconSize: 30,
                onPressed: () => setState(() => _emojis = !_emojis),
                icon: Icon(
                  Icons.emoji_emotions_rounded,
                  color: _emojis ? AppColors.mint : Colors.white70,
                ),
              ),
              IconButton(
                tooltip: i18n.t('send_gift'),
                iconSize: 30,
                onPressed: _gift,
                icon: const Icon(
                  Icons.card_giftcard_rounded,
                  color: Color(0xFFFFC94D),
                ),
              ),
            ],
      onTyping: () {
        if (_emojis) setState(() => _emojis = false);
      },
      onSend: (t) => _run(
        () => rooms.sendChat(
          t,
          me,
          session.me!.displayName,
          session.me!.avatarUrl,
        ),
      ),
    );
    // Mic and camera (who can talk), and a hand for everyone.
    final controls = <_Control>[
      if (rooms.canSpeak) ...[
        if (rooms.camOn && !kIsWeb)
          _Control(
            icon: Icons.cameraswitch_rounded,
            label: i18n.t('room_switch_camera'),
            active: false,
            onTap: () => _run(rooms.switchCamera),
          ),
        _Control(
          icon: rooms.camOn
              ? Icons.videocam_rounded
              : Icons.videocam_off_rounded,
          label: i18n.t(rooms.camOn ? 'room_camera_off' : 'room_camera_on'),
          active: rooms.camOn,
          onTap: () => _run(() => rooms.setCamera(!rooms.camOn)),
        ),
        _Control(
          icon: rooms.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
          label: i18n.t(rooms.micOn ? 'room_mute' : 'room_unmute'),
          active: rooms.micOn,
          onTap: () => _run(() => rooms.setMic(!rooms.micOn)),
        ),
      ],
      // Anyone can raise a hand: listeners to ask to speak, the host and
      // speakers for attention.
      _Control(
        icon: Icons.back_hand_rounded,
        label: i18n.t(
          mine?.handRaised == true ? 'room_lower_hand' : 'room_raise_hand',
        ),
        active: mine?.handRaised == true,
        onTap: () => _run(() => rooms.raiseHand(!(mine?.handRaised ?? false))),
      ),
    ];
    final buttons = <Widget>[
      for (final (i, c) in controls.indexed) ...[
        if (i > 0) const SizedBox(width: 10),
        _RoundButton(
          icon: c.icon,
          label: c.label,
          active: c.active,
          onTap: c.onTap,
        ),
      ],
    ];

    final connectingNote = rooms.connecting
        ? Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              i18n.t('room_connecting'),
              style: text.bodySmall?.copyWith(color: Colors.white54),
            ),
          )
        : const SizedBox.shrink();

    final layoutButton = IconButton(
      tooltip: i18n.t(grid ? 'room_layout_speaker' : 'room_layout_grid'),
      onPressed: () => rooms.setLayout(grid ? 'speaker' : 'grid'),
      icon: Icon(grid ? Icons.person_rounded : Icons.grid_view_rounded),
    );

    final Widget body;
    if (wide) {
      body = Column(
        children: [
          ...notices,
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: kFrameWidth),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _Panel(child: stage)),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: 340,
                        child: _Panel(
                          child: Column(
                            children: [
                              Expanded(child: chatList),
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: chatInput,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Mic / camera / hand, then emojis and gift, in one row.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Row(
                children: [
                  ...buttons,
                  const SizedBox(width: 20),
                  Expanded(child: ReactionBar(onReact: rooms.react)),
                  const SizedBox(width: 10),
                  GiftButton(onPressed: _gift),
                ],
              ),
            ),
          ),
          connectingNote,
        ],
      );
    } else {
      body = Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Row(
              children: [
                Flexible(child: fee),
                const Spacer(),
                gifts,
                const SizedBox(width: 8),
                if (hands != null) ...[hands, const SizedBox(width: 8)],
                people,
              ],
            ),
          ),
          ...notices,
          // The stage, with the chat over its lower part.
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) => Stack(
                children: [
                  Positioned.fill(child: stage),
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 4,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: c.maxHeight * 0.42,
                      ),
                      child: chatList,
                    ),
                  ),
                  // Mic / camera / hand: one button to drag anywhere.
                  Positioned.fill(
                    child: _FloatingControls(
                      controls: controls,
                      icon: rooms.canSpeak
                          ? (rooms.micOn
                                ? Icons.mic_rounded
                                : Icons.mic_off_rounded)
                          : Icons.back_hand_rounded,
                      active: rooms.canSpeak
                          ? rooms.micOn
                          : mine?.handRaised == true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_emojis)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: ReactionBar(onReact: rooms.react),
            ),
          // Leave and end are in the ⋮ menu.
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: chatInput,
            ),
          ),
          connectingNote,
        ],
      );
    }

    return Scaffold(
      backgroundColor: AppColors.night,
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        titleSpacing: wide ? 8 : null,
        title: wide
            ? Row(
                children: [
                  Flexible(child: _Title(room.title)),
                  const SizedBox(width: 16),
                  fee,
                  const SizedBox(width: 12),
                  gifts,
                  const SizedBox(width: 8),
                  if (hands != null) ...[hands, const SizedBox(width: 8)],
                  people,
                ],
              )
            : _Title(room.title),
        actions: [
          layoutButton,
          if (wide) ...[
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              onPressed: _share,
              icon: const Icon(Icons.share_rounded, size: 18),
              label: Text(i18n.t('room_share')),
            ),
            if (rooms.isManager)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.rose,
                    side: const BorderSide(color: AppColors.rose),
                    minimumSize: const Size(0, 40),
                  ),
                  onPressed: _end,
                  child: Text(i18n.t('room_end')),
                ),
              ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.rose,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 40),
                shape: const StadiumBorder(),
              ),
              onPressed: () => _leave(me),
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: Text(i18n.t('room_leave')),
            ),
            const SizedBox(width: 20),
          ] else
            // Phones: invite, leave and end in one menu.
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert_rounded),
              color: const Color(0xFF241F3D),
              onSelected: (v) => switch (v) {
                'invite' => _share(),
                'leave' => _leave(me),
                'end' => _end(),
                _ => null,
              },
              itemBuilder: (_) => [
                for (final (v, icon, label, color) in [
                  (
                    'invite',
                    Icons.person_add_alt_1_rounded,
                    'room_invite',
                    Colors.white,
                  ),
                  ('leave', Icons.logout_rounded, 'room_leave', Colors.white),
                  if (rooms.isManager)
                    (
                      'end',
                      Icons.stop_circle_rounded,
                      'room_end',
                      AppColors.rose,
                    ),
                ])
                  PopupMenuItem(
                    value: v,
                    child: Row(
                      children: [
                        Icon(icon, color: color, size: 20),
                        const SizedBox(width: 12),
                        Text(i18n.t(label), style: TextStyle(color: color)),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(child: body),
          // Emojis and gifts float up over everything.
          Positioned.fill(child: ReactionLayer(reactions: rooms.reactions)),
        ],
      ),
    );
  }
}

/// Speaker view: the one talking, alone on the stage: their camera filling
/// it, else their photo large with a glow while they talk.
class _Spotlight extends StatelessWidget {
  const _Spotlight({
    required this.person,
    required this.track,
    required this.speaking,
    required this.mine,
    required this.empty,
    required this.onTap,
  });
  final RoomPerson? person;
  final lk.VideoTrack? track;
  final bool speaking;
  final bool mine;
  final String empty;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = person;
    if (p == null) {
      return Center(
        child: Text(empty, style: const TextStyle(color: Colors.white54)),
      );
    }
    final t = track;
    if (t != null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: _VideoTile(
          person: p,
          track: t,
          speaking: speaking,
          mine: mine,
          onTap: onTap ?? () {},
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final size = (min(c.maxWidth, c.maxHeight) * 0.38).clamp(96.0, 200.0);
        return Align(
          // A little above the middle: the chat covers the bottom on phones.
          alignment: const Alignment(0, -0.35),
          child: GestureDetector(
            onTap: onTap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: speaking ? AppColors.mint : Colors.white12,
                      width: 4,
                    ),
                    boxShadow: speaking
                        ? [
                            BoxShadow(
                              color: AppColors.mint.withValues(alpha: 0.5),
                              blurRadius: 30,
                            ),
                          ]
                        : null,
                  ),
                  child: GradientAvatar(
                    name: p.name,
                    size: size,
                    imageUrl: p.avatarUrl,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  mine ? '${p.name} •' : p.name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Live chat, newest at the bottom. Over the stage on phones (no panel, a
/// shadow behind the text), in its own panel on desktop.
class _ChatList extends StatelessWidget {
  const _ChatList({
    required this.messages,
    required this.me,
    required this.empty,
    required this.overlay,
  });
  final List<RoomChat> messages;
  final String me;
  final String empty;
  final bool overlay;

  @override
  Widget build(BuildContext context) {
    if (messages.isEmpty) {
      return Align(
        alignment: overlay ? Alignment.bottomLeft : Alignment.center,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            empty,
            textAlign: overlay ? TextAlign.start : TextAlign.center,
            style: const TextStyle(color: Colors.white54, fontSize: 13),
          ),
        ),
      );
    }
    final list = ListView.builder(
      reverse: true,
      shrinkWrap: overlay,
      padding: EdgeInsets.symmetric(vertical: 8, horizontal: overlay ? 0 : 12),
      itemCount: messages.length,
      itemBuilder: (context, i) {
        final m = messages[messages.length - 1 - i];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
              decoration: BoxDecoration(
                color: overlay
                    ? Colors.black.withValues(alpha: 0.35)
                    : Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GradientAvatar(
                    name: m.fromName,
                    size: 24,
                    imageUrl: m.avatarUrl,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text:
                                '${m.fromId == me ? '${m.fromName} •' : m.fromName}  ',
                            style: TextStyle(
                              color: m.fromId == me
                                  ? AppColors.mint
                                  : const Color(0xFFFFC94D),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          TextSpan(text: m.text),
                        ],
                      ),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (!overlay) return list;
    // Fade the oldest lines out at the top.
    return ShaderMask(
      shaderCallback: (r) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white],
        stops: [0, 0.25],
      ).createShader(r),
      blendMode: BlendMode.dstIn,
      child: list,
    );
  }
}

/// Writing a chat message.
class _ChatInput extends StatefulWidget {
  const _ChatInput({
    required this.hint,
    required this.onSend,
    this.extras = const [],
    this.onTyping,
  });
  final String hint;
  final ValueChanged<String> onSend;

  /// Buttons shown in the field while it is empty, in place of send.
  final List<Widget> extras;

  /// Called when the first letter is typed.
  final VoidCallback? onTyping;

  @override
  State<_ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends State<_ChatInput> {
  final _c = TextEditingController();
  bool _typing = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(() {
      final typing = _c.text.isNotEmpty;
      if (typing == _typing) return;
      setState(() => _typing = typing);
      if (typing) widget.onTyping?.call();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _send() {
    final t = _c.text.trim();
    if (t.isEmpty) return;
    widget.onSend(t);
    _c.clear();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _c,
    maxLength: 300,
    textInputAction: TextInputAction.send,
    onSubmitted: (_) => _send(),
    style: const TextStyle(color: Colors.white),
    cursorColor: AppColors.mint,
    decoration: InputDecoration(
      hintText: widget.hint,
      hintStyle: const TextStyle(color: Colors.white54),
      counterText: '',
      isDense: true,
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.1),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(24),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(24),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(24),
        borderSide: const BorderSide(color: Colors.white24),
      ),
      suffixIcon: widget.extras.isNotEmpty && !_typing
          ? Row(mainAxisSize: MainAxisSize.min, children: widget.extras)
          : IconButton(
              onPressed: _send,
              icon: const Icon(Icons.send_rounded, color: AppColors.mint),
            ),
    ),
  );
}

class _Title extends StatelessWidget {
  const _Title(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Text(
    title,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(
      color: Colors.white,
      fontSize: 18,
      fontWeight: FontWeight.w700,
    ),
  );
}

/// A soft card on the dark background (desktop layout).
class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.04),
      borderRadius: BorderRadius.circular(24),
      border: Border.all(color: Colors.white10),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 12),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white70,
        fontWeight: FontWeight.w700,
        fontSize: 13,
        letterSpacing: 0.4,
      ),
    ),
  );
}

/// People as avatars with names: a glow round whoever is talking, a hand
/// on raised hands.
class _Grid extends StatelessWidget {
  const _Grid({
    required this.size,
    required this.people,
    required this.speaking,
    required this.me,
    required this.onTap,
  });
  final double size;
  final List<RoomPerson> people;
  final Set<String> speaking;
  final String me;
  final ValueChanged<RoomPerson> onTap;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 12,
      runSpacing: 16,
      children: [
        for (final p in people)
          SizedBox(
            width: size + 20,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => onTap(p),
              child: Column(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: speaking.contains(p.id)
                                ? AppColors.mint
                                : Colors.transparent,
                            width: 3,
                          ),
                          boxShadow: speaking.contains(p.id)
                              ? [
                                  BoxShadow(
                                    color: AppColors.mint.withValues(
                                      alpha: 0.5,
                                    ),
                                    blurRadius: 14,
                                  ),
                                ]
                              : null,
                        ),
                        child: GradientAvatar(
                          name: p.name,
                          size: size,
                          imageUrl: p.avatarUrl,
                        ),
                      ),
                      if (p.handRaised)
                        const Positioned(
                          right: -2,
                          top: -2,
                          child: Text('✋', style: TextStyle(fontSize: 20)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    p.id == me ? '${p.name} •' : p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Speakers with their camera on: one big tile, or two or three across.
class _VideoGrid extends StatelessWidget {
  const _VideoGrid({
    required this.tiles,
    required this.wide,
    required this.speaking,
    required this.me,
    required this.onTap,
  });
  final List<(RoomPerson, lk.VideoTrack)> tiles;

  /// Desktop: webcams are landscape, tiles 16:9.
  final bool wide;
  final Set<String> speaking;
  final String me;
  final ValueChanged<RoomPerson> onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final n = tiles.length;
      final cols = wide
          ? (n == 1 ? 1 : (n <= 4 ? 2 : 3))
          : (n == 1 ? 1 : (c.maxWidth >= 720 ? 3 : 2));
      const gap = 10.0;
      // Desktop: one alone isn't stretched across the whole stage.
      final maxW = wide && n == 1 ? 760.0 : c.maxWidth;
      final w = (maxW - gap * (cols - 1)) / cols;
      // Phones: one alone wide, several portrait (as phone cameras are).
      final h = wide
          ? w * 9 / 16
          : (cols == 1 ? (w * 3 / 4).clamp(0.0, 420.0) : w * 4 / 3);
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final (p, track) in tiles)
            SizedBox(
              width: w,
              height: h,
              child: _VideoTile(
                person: p,
                track: track,
                speaking: speaking.contains(p.id),
                mine: p.id == me,
                onTap: () => onTap(p),
              ),
            ),
        ],
      );
    },
  );
}

class _VideoTile extends StatelessWidget {
  const _VideoTile({
    required this.person,
    required this.track,
    required this.speaking,
    required this.mine,
    required this.onTap,
  });
  final RoomPerson person;
  final lk.VideoTrack track;
  final bool speaking;
  final bool mine;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: speaking ? AppColors.mint : Colors.white12,
          width: speaking ? 3 : 1,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            lk.VideoTrackRenderer(
              track,
              key: ValueKey(track.sid ?? track.hashCode),
              fit: lk.VideoViewFit.cover,
            ),
            // Name (and role) over the bottom of the picture.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 16, 10, 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black54],
                  ),
                ),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        mine ? '${person.name} •' : person.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A small round icon action in a list row.
class _ActionIcon extends StatelessWidget {
  const _ActionIcon({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    icon: Icon(icon, color: color),
    style: IconButton.styleFrom(backgroundColor: color.withValues(alpha: 0.14)),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  static const size = 56.0;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: Material(
      color: active ? AppColors.mint : Colors.white.withValues(alpha: 0.12),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, color: active ? AppColors.night : Colors.white),
        ),
      ),
    ),
  );
}

/// One mic / camera / hand action.
class _Control {
  const _Control({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
}

/// Phones: one round button over the stage that can be dragged anywhere;
/// a tap opens its actions right beside it (toward the roomier side), a
/// tap elsewhere closes them.
class _FloatingControls extends StatefulWidget {
  const _FloatingControls({
    required this.controls,
    required this.icon,
    required this.active,
  });
  final List<_Control> controls;
  final IconData icon;
  final bool active;

  @override
  State<_FloatingControls> createState() => _FloatingControlsState();
}

class _FloatingControlsState extends State<_FloatingControls> {
  /// Where it was left, as a fraction of the stage, for the rest of the run.
  static Offset _spot = const Offset(1, 0.55);

  static const _size = 56.0;
  static const _item = 48.0;
  static const _gap = 10.0;
  static const _margin = 8.0;

  bool _open = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final w = max(c.maxWidth - _size - 2 * _margin, 0.0);
      final h = max(c.maxHeight - _size - 2 * _margin, 0.0);
      final x = _margin + _spot.dx.clamp(0.0, 1.0) * w;
      final y = _margin + _spot.dy.clamp(0.0, 1.0) * h;
      final right = x + _size / 2 > c.maxWidth / 2;
      final up = y + _size / 2 > c.maxHeight / 2;
      final n = widget.controls.length;

      final menu = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: right
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          for (final (i, ctl) in widget.controls.indexed) ...[
            if (i > 0) const SizedBox(height: _gap),
            _MenuItem(control: ctl, labelFirst: right),
          ],
        ],
      );

      return Stack(
        children: [
          if (_open)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _open = false),
              ),
            ),
          if (_open)
            Positioned(
              left: right ? null : x + (_size - _item) / 2,
              right: right
                  ? c.maxWidth - x - _size + (_size - _item) / 2
                  : null,
              top: up ? null : y + _size + _gap,
              bottom: up ? c.maxHeight - y + _gap : null,
              child: SizedBox(height: n * _item + (n - 1) * _gap, child: menu),
            ),
          Positioned(
            left: x,
            top: y,
            child: GestureDetector(
              onTap: () => setState(() => _open = !_open),
              onPanUpdate: (d) => setState(() {
                _spot = Offset(
                  w == 0 ? 0 : ((x - _margin + d.delta.dx) / w).clamp(0, 1),
                  h == 0 ? 0 : ((y - _margin + d.delta.dy) / h).clamp(0, 1),
                );
              }),
              child: Material(
                color: widget.active ? AppColors.mint : const Color(0xFF2E2850),
                shape: const CircleBorder(
                  side: BorderSide(color: Colors.white24),
                ),
                elevation: 8,
                child: SizedBox(
                  width: _size,
                  height: _size,
                  child: Icon(
                    _open ? Icons.close_rounded : widget.icon,
                    color: widget.active ? AppColors.night : Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// An action in the floating menu: its round button with a label beside.
class _MenuItem extends StatelessWidget {
  const _MenuItem({required this.control, required this.labelFirst});
  final _Control control;
  final bool labelFirst;

  @override
  Widget build(BuildContext context) {
    final label = GestureDetector(
      onTap: control.onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          control.label,
          style: const TextStyle(color: Colors.white, fontSize: 13),
        ),
      ),
    );
    final button = Material(
      color: control.active ? AppColors.mint : const Color(0xFF2E2850),
      shape: const CircleBorder(),
      elevation: 6,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: control.onTap,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Icon(
            control.icon,
            color: control.active ? AppColors.night : Colors.white,
          ),
        ),
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: labelFirst
          ? [label, const SizedBox(width: 8), button]
          : [button, const SizedBox(width: 8), label],
    );
  }
}

import 'dart:async';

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

/// Inside the room I'm in: speakers on top (their camera when it's on, else
/// their photo, with a glow while they talk), then listeners; mic, camera,
/// raise hand and leave at the bottom. The host and co-hosts tap someone to
/// let them speak, move them back, or remove them; the host also names
/// co-hosts. Anyone can share the room's link.
class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key});

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  late final RoomsService _rooms = context.read<RoomsService>();
  String _lastRole = '';
  StreamSubscription<RoomGift>? _giftSub;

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

  /// Everyone listening, in a sheet (from the strip's "+N").
  Future<void> _allListeners(List<RoomPerson> people, String me) async {
    final i18n = context.read<I18n>();
    final pick = await showModalBottomSheet<RoomPerson>(
      context: context,
      backgroundColor: AppColors.night,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              _SectionTitle('${i18n.t('room_listeners')} · ${people.length}'),
              _Grid(
                size: 56,
                people: people,
                speaking: const {},
                me: me,
                onTap: (p) => Navigator.pop(ctx, p),
              ),
            ],
          ),
        ),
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
        if (await confirm(
          context,
          i18n.t('room_kick_confirm', {'name': p.name}),
          action: i18n.t('room_kick'),
          keepKey: 'cancel',
        )) {
          await _run(() => _rooms.kick(p.id));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final rooms = context.watch<RoomsService>();
    final wallet = context.watch<WalletService>();
    final me = context.read<Session>().me!.id;
    final room = rooms.current;
    if (room == null) return const Scaffold(backgroundColor: AppColors.night);
    final members = room.members;
    final speakers = members.where((m) => m.canSpeak).toList();
    // Speakers with their camera on get a video tile; the rest a photo.
    final videos = [
      for (final p in speakers)
        if (rooms.videoOf(p.id) case final t?) (p, t),
    ];
    final faces = speakers
        .where((p) => !videos.any((v) => v.$1.id == p.id))
        .toList();
    final listeners = members.where((m) => !m.canSpeak).toList();
    final mine = members.where((m) => m.id == me).firstOrNull;
    final text = Theme.of(context).textTheme;
    // Desktop and tablets: speakers on a stage, listeners in a side panel,
    // the controls in a floating bar.
    final wide = MediaQuery.sizeOf(context).width >= 900;

    final info = Row(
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
        if (wide) const SizedBox(width: 16) else const Spacer(),
        const Icon(Icons.headphones_rounded, size: 16, color: Colors.white60),
        const SizedBox(width: 4),
        Text(
          i18n.t('room_in', {'n': '${members.length}'}),
          style: const TextStyle(color: Colors.white60),
        ),
      ],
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

    final stage = <Widget>[
      _SectionTitle(i18n.t('room_speakers')),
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
    ];

    // Listeners: one row under the stage, as many as fit; the rest behind
    // a "+N" that opens them all.
    final strip = listeners.isEmpty
        ? null
        : _ListenerStrip(
            people: listeners,
            title: '${i18n.t('room_listeners')} · ${listeners.length}',
            me: me,
            onTap: (p) => _personMenu(p, me),
            onMore: () => _allListeners(listeners, me),
          );

    // Mic, camera, hand.
    final buttons = <Widget>[
      if (rooms.canSpeak) ...[
        if (rooms.camOn && !kIsWeb) ...[
          _RoundButton(
            icon: Icons.cameraswitch_rounded,
            label: i18n.t('room_switch_camera'),
            active: false,
            onTap: () => _run(rooms.switchCamera),
          ),
          const SizedBox(width: 10),
        ],
        _RoundButton(
          icon: rooms.camOn
              ? Icons.videocam_rounded
              : Icons.videocam_off_rounded,
          label: i18n.t(rooms.camOn ? 'room_camera_off' : 'room_camera_on'),
          active: rooms.camOn,
          onTap: () => _run(() => rooms.setCamera(!rooms.camOn)),
        ),
        const SizedBox(width: 10),
        _RoundButton(
          icon: rooms.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
          label: i18n.t(rooms.micOn ? 'room_mute' : 'room_unmute'),
          active: rooms.micOn,
          onTap: () => _run(() => rooms.setMic(!rooms.micOn)),
        ),
      ] else
        _RoundButton(
          icon: Icons.back_hand_rounded,
          label: i18n.t(
            mine?.handRaised == true ? 'room_lower_hand' : 'room_raise_hand',
          ),
          active: mine?.handRaised == true,
          onTap: () =>
              _run(() => rooms.raiseHand(!(mine?.handRaised ?? false))),
        ),
    ];

    // Emojis for everyone, and a gift for someone speaking.
    final cheer = Row(
      children: [
        Expanded(child: ReactionBar(onReact: rooms.react)),
        const SizedBox(width: 10),
        GiftButton(onPressed: _gift),
      ],
    );

    final connectingNote = rooms.connecting
        ? Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              i18n.t('room_connecting'),
              style: text.bodySmall?.copyWith(color: Colors.white54),
            ),
          )
        : const SizedBox.shrink();

    return Scaffold(
      backgroundColor: AppColors.night,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        titleSpacing: wide ? 8 : null,
        title: wide
            ? Row(
                children: [
                  Flexible(child: _Title(room.title)),
                  const SizedBox(width: 20),
                  info,
                ],
              )
            : _Title(room.title),
        actions: [
          if (wide)
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              onPressed: _share,
              icon: const Icon(Icons.ios_share_rounded, size: 18),
              label: Text(i18n.t('room_share')),
            )
          else
            IconButton(
              tooltip: i18n.t('room_share'),
              onPressed: _share,
              icon: const Icon(Icons.ios_share_rounded),
            ),
          if (rooms.isManager)
            Padding(
              padding: EdgeInsets.only(left: wide ? 8 : 0),
              child: wide
                  ? OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.rose,
                        side: const BorderSide(color: AppColors.rose),
                        minimumSize: const Size(0, 40),
                      ),
                      onPressed: _end,
                      child: Text(i18n.t('room_end')),
                    )
                  : TextButton(
                      onPressed: _end,
                      child: Text(
                        i18n.t('room_end'),
                        style: const TextStyle(color: AppColors.rose),
                      ),
                    ),
            ),
          SizedBox(width: wide ? 20 : 4),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: wide
                ? Column(
                    children: [
                      ...notices,
                      Expanded(
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: kFrameWidth,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: _Panel(
                                      child: ListView(
                                        padding: const EdgeInsets.all(20),
                                        children: stage,
                                      ),
                                    ),
                                  ),
                                  if (strip != null) ...[
                                    const SizedBox(height: 12),
                                    _Panel(
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          12,
                                          16,
                                          12,
                                        ),
                                        child: strip,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 560),
                          child: cheer,
                        ),
                      ),
                      // The controls: a floating bar in the middle.
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(40),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ...buttons,
                              const SizedBox(width: 12),
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.rose,
                                  foregroundColor: Colors.white,
                                  minimumSize: const Size(140, 56),
                                  shape: const StadiumBorder(),
                                ),
                                onPressed: () => _leave(me),
                                icon: const Icon(Icons.logout_rounded),
                                label: Text(i18n.t('room_leave')),
                              ),
                            ],
                          ),
                        ),
                      ),
                      connectingNote,
                    ],
                  )
                : Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                        child: info,
                      ),
                      ...notices,
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                          children: stage,
                        ),
                      ),
                      if (strip != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          child: strip,
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        child: cheer,
                      ),
                      // Leave, then mic / camera / hand.
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                          child: Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    side: const BorderSide(
                                      color: Colors.white38,
                                    ),
                                    minimumSize: const Size(0, 52),
                                  ),
                                  onPressed: () => _leave(me),
                                  icon: const Icon(Icons.logout_rounded),
                                  label: Text(i18n.t('room_leave')),
                                ),
                              ),
                              const SizedBox(width: 12),
                              ...buttons,
                            ],
                          ),
                        ),
                      ),
                      connectingNote,
                    ],
                  ),
          ),
          // Emojis and gifts float up over everything.
          Positioned.fill(child: ReactionLayer(reactions: rooms.reactions)),
        ],
      ),
    );
  }
}

/// Listeners in one row: as many as fit the width, then "+N".
class _ListenerStrip extends StatelessWidget {
  const _ListenerStrip({
    required this.people,
    required this.title,
    required this.me,
    required this.onTap,
    required this.onMore,
  });
  final List<RoomPerson> people;
  final String title;
  final String me;
  final ValueChanged<RoomPerson> onTap;
  final VoidCallback onMore;

  static const _avatar = 44.0;
  static const _item = 60.0;
  static const _gap = 6.0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      _SectionTitle(title),
      LayoutBuilder(
        builder: (context, c) {
          final fit = ((c.maxWidth + _gap) / (_item + _gap)).floor().clamp(
            1,
            1000,
          );
          // Everyone fits, or keep the last slot for "+N".
          final shown = people.length <= fit ? people.length : fit - 1;
          final more = people.length - shown;
          return Row(
            children: [
              for (final p in people.take(shown)) ...[
                _ListenerChip(
                  person: p,
                  mine: p.id == me,
                  onTap: () => onTap(p),
                ),
                const SizedBox(width: _gap),
              ],
              if (more > 0)
                SizedBox(
                  width: _item,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: onMore,
                    child: Column(
                      children: [
                        Container(
                          width: _avatar,
                          height: _avatar,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(alpha: 0.12),
                          ),
                          child: Text(
                            '+$more',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(' ', style: TextStyle(fontSize: 11)),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ],
  );
}

class _ListenerChip extends StatelessWidget {
  const _ListenerChip({
    required this.person,
    required this.mine,
    required this.onTap,
  });
  final RoomPerson person;
  final bool mine;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: _ListenerStrip._item,
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Column(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              GradientAvatar(
                name: person.name,
                size: _ListenerStrip._avatar,
                imageUrl: person.avatarUrl,
              ),
              if (person.handRaised)
                const Positioned(
                  right: -4,
                  top: -4,
                  child: Text('✋', style: TextStyle(fontSize: 16)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            mine ? '${person.name} •' : person.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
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

/// People as avatars with names: a glow round whoever is talking, a crown
/// on the host, a hand on raised hands.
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
                  if (p.isManager) _RoleLabel(p),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// "Host" or "Co-host" under a name.
class _RoleLabel extends StatelessWidget {
  const _RoleLabel(this.p);
  final RoomPerson p;

  @override
  Widget build(BuildContext context) => Text(
    context.watch<I18n>().t(p.isHost ? 'room_host' : 'room_cohost'),
    style: const TextStyle(
      color: Color(0xFFFFC94D),
      fontSize: 11,
      fontWeight: FontWeight.w700,
    ),
  );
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
                    if (person.isManager) ...[
                      const SizedBox(width: 6),
                      _RoleLabel(person),
                    ],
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
          width: 56,
          height: 56,
          child: Icon(icon, color: active ? AppColors.night : Colors.white),
        ),
      ),
    ),
  );
}

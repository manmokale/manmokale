import 'dart:math' as math;
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart'
    show RTCVideoView, RTCVideoViewObjectFit;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/call_service.dart';
import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../services/wallet.dart';
import '../widgets/gift_sheet.dart';
import '../services/stories.dart';
import '../widgets/call_overlay.dart';
import '../widgets/paid_call.dart';
import '../widgets/reactions.dart';
import 'wallet_screen.dart';

String formatDuration(int seconds) {
  final h = seconds ~/ 3600, m = (seconds % 3600) ~/ 60, s = seconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

const _white70 = Color(0xB3FFFFFF);

/// The call screen's colors: dark on the light background, like the rest of
/// the app, and white while the other person's video fills the screen.
class _Tone extends InheritedWidget {
  const _Tone({required this.onVideo, required super.child});
  final bool onVideo;

  static _Tone of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<_Tone>()!;

  /// Text and icons.
  Color get fg => onVideo ? Colors.white : AppColors.ink;

  /// Secondary text.
  Color get soft => onVideo ? _white70 : AppColors.muted;

  /// Fill of round buttons and pills.
  Color get glass => onVideo
      ? Colors.white.withValues(alpha: 0.14)
      : AppColors.violet.withValues(alpha: 0.08);

  /// Dividers and tracks.
  Color get line =>
      onVideo ? Colors.white24 : AppColors.violet.withValues(alpha: 0.18);

  @override
  bool updateShouldNotify(_Tone old) => old.onVideo != onVideo;
}

/// Searching -> connecting -> in call -> summary, all driven by CallService.
class CallScreen extends StatefulWidget {
  const CallScreen({super.key});

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  @override
  void initState() {
    super.initState();
    CallUi.shown();
  }

  @override
  void dispose() {
    CallUi.hidden();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final calls = context.watch<CallService>();
    final i18n = context.watch<I18n>();
    final busy = calls.busy;

    final Widget body = switch (calls.phase) {
      CallPhase.searching => _Searching(
        key: const ValueKey('s'),
        i18n: i18n,
        calls: calls,
      ),
      CallPhase.ringing => _Ringing(
        key: const ValueKey('r'),
        i18n: i18n,
        calls: calls,
      ),
      CallPhase.connecting || CallPhase.inCall => _InCall(
        key: const ValueKey('c'),
        i18n: i18n,
        calls: calls,
      ),
      CallPhase.ended => _Ended(
        key: const ValueKey('e'),
        i18n: i18n,
        calls: calls,
      ),
      CallPhase.noMatch => _Message(
        key: const ValueKey('n'),
        i18n: i18n,
        icon: Icons.hourglass_empty_rounded,
        text: i18n.t('no_match'),
        retry: true,
      ),
      CallPhase.error => _Message(
        key: const ValueKey('x'),
        i18n: i18n,
        icon: Icons.error_outline_rounded,
        text: i18n.error(calls.errorCode ?? ''),
        retry: false,
      ),
      CallPhase.idle => const SizedBox.shrink(),
    };

    // Back during a call minimizes it (the call keeps going and a bar on
    // top of the app returns to it); while searching, use Cancel.
    final onVideo = _videoLive(calls);
    return PopScope(
      canPop: calls.phase != CallPhase.searching,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !busy) calls.backToIdle();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: onVideo ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: _Tone(
          onVideo: onVideo,
          child: Scaffold(
            backgroundColor: onVideo ? Colors.black : const Color(0xFFFFF7FA),
            body: AuroraBackground(
              vivid: true,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Video call: their video fills the screen, under everything.
                  if (_videoLive(calls)) ...[
                    RTCVideoView(
                      calls.remoteVideo!,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x99000000),
                            Color(0x00000000),
                            Color(0x00000000),
                            Color(0xB3000000),
                          ],
                          stops: [0, 0.22, 0.6, 1],
                        ),
                      ),
                    ),
                  ],
                  SafeArea(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 400),
                            transitionBuilder: (child, a) => FadeTransition(
                              opacity: a,
                              child: ScaleTransition(
                                scale: Tween(begin: 0.96, end: 1.0).animate(a),
                                child: child,
                              ),
                            ),
                            child: body,
                          ),
                        ),
                      ),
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
}

/// A video call whose other side's video is showing.
bool _videoLive(CallService c) =>
    c.video &&
    c.remoteVideoReady &&
    c.remoteVideo != null &&
    (c.phase == CallPhase.connecting || c.phase == CallPhase.inCall);

TextStyle? _title(BuildContext c) =>
    Theme.of(c).textTheme.headlineSmall
        ?.copyWith(color: _Tone.of(c).fg, fontWeight: FontWeight.w700);

class _Searching extends StatefulWidget {
  const _Searching({super.key, required this.i18n, required this.calls});
  final I18n i18n;
  final CallService calls;

  @override
  State<_Searching> createState() => _SearchingState();
}

class _SearchingState extends State<_Searching> {
  // Kept by the service: the search goes on after someone it rang says no.
  late final _started = widget.calls.searchStartedAt ?? DateTime.now();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.i18n;
    final me = context.read<Session>().me;
    final waited = DateTime.now().difference(_started).inSeconds;
    final offer = widget.calls.offer;
    if (offer != null) {
      return _OfferCard(i18n: i18n, calls: widget.calls, offer: offer);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Spacer(),
        Center(
          child: PulseRings(
            size: 280,
            child: GradientAvatar(
              name: me?.displayName ?? '',
              size: 110,
              imageUrl: me?.avatarUrl,
            ),
          ),
        ),
        const SizedBox(height: 32),
        Text(
          i18n.t('searching'),
          textAlign: TextAlign.center,
          style: _title(context),
        ),
        const SizedBox(height: 10),
        Text(
          formatDuration(waited),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: _Tone.of(context).soft,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const Spacer(),
        _GlassPillButton(
          icon: Icons.close_rounded,
          label: i18n.t('cancel'),
          onTap: () {
            widget.calls.cancelSearch();
            Navigator.pop(context);
          },
        ),
      ],
    );
  }
}

/// The search found someone ready to receive calls who charges: who they
/// are, their rate, and Call or Skip (skip searches on).
class _OfferCard extends StatelessWidget {
  const _OfferCard({
    required this.i18n,
    required this.calls,
    required this.offer,
  });
  final I18n i18n;
  final CallService calls;
  final MatchOffer offer;

  @override
  Widget build(BuildContext context) {
    final p = offer.peer;
    final text = Theme.of(context).textTheme;
    final tone = _Tone.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Spacer(),
        Center(
          child: GradientAvatar(name: p.name, size: 130, imageUrl: p.avatarUrl),
        ),
        const SizedBox(height: 28),
        Text(
          i18n.t('match_offer_title'),
          textAlign: TextAlign.center,
          style: text.titleMedium?.copyWith(color: tone.soft),
        ),
        const SizedBox(height: 6),
        Text(p.name, textAlign: TextAlign.center, style: _title(context)),
        const SizedBox(height: 14),
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: tone.glass,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.call_rounded, color: tone.fg, size: 18),
                const SizedBox(width: 8),
                Text(
                  rateLabel(context, offer.rate),
                  style: text.titleMedium?.copyWith(
                    color: tone.fg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          i18n.t('match_offer_paid', {'name': p.name}),
          textAlign: TextAlign.center,
          style: text.bodyMedium?.copyWith(color: tone.soft),
        ),
        const Spacer(),
        Row(
          children: [
            Expanded(
              child: _GlassPillButton(
                icon: Icons.skip_next_rounded,
                label: i18n.t('match_offer_skip'),
                onTap: calls.skipOffer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: GradientButton(
                label: i18n.t('match_offer_call'),
                icon: Icons.call_rounded,
                onPressed: calls.acceptOffer,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: () {
            calls.cancelSearch();
            Navigator.pop(context);
          },
          child: Text(i18n.t('cancel'), style: TextStyle(color: tone.soft)),
        ),
      ],
    );
  }
}

/// Calling a friend: their face, "Calling…", and a button to stop.
class _Ringing extends StatelessWidget {
  const _Ringing({super.key, required this.i18n, required this.calls});
  final I18n i18n;
  final CallService calls;

  @override
  Widget build(BuildContext context) {
    final peer = calls.peer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: IconButton(
            tooltip: i18n.t('minimize_call'),
            onPressed: () => Navigator.maybePop(context),
            style: IconButton.styleFrom(
              backgroundColor: _Tone.of(context).glass,
            ),
            icon: Icon(
              Icons.keyboard_arrow_down_rounded,
              color: _Tone.of(context).fg,
            ),
          ),
        ),
        const Spacer(),
        Center(
          child: PulseRings(
            size: 280,
            child: GradientAvatar(
              name: peer?.name ?? '',
              size: 110,
              imageUrl: peer?.avatarUrl,
            ),
          ),
        ),
        const SizedBox(height: 32),
        Text(
          i18n.t('calling_name', {'name': peer?.name ?? ''}),
          textAlign: TextAlign.center,
          style: _title(context),
        ),
        const SizedBox(height: 10),
        Text(
          [
            if (calls.foundBySearch) i18n.t('found_for_you'),
            if (calls.video) i18n.t('video_call'),
            calls.ringId == null ? i18n.t('connecting') : i18n.t('ringing'),
          ].join(' · '),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: _Tone.of(context).soft),
        ),
        const Spacer(),
        Center(
          child: _CallButton(
            icon: Icons.call_end_rounded,
            label: i18n.t('end_call'),
            danger: true,
            onTap: () {
              calls.cancelRing();
              Navigator.maybePop(context);
            },
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _InCall extends StatefulWidget {
  const _InCall({super.key, required this.i18n, required this.calls});
  final I18n i18n;
  final CallService calls;

  @override
  State<_InCall> createState() => _InCallState();
}

class _InCallState extends State<_InCall> {
  Timer? _tick;
  // The latest paid gift stays pinned at the top until its receiver removes
  // it (or a newer gift replaces it).
  Reaction? _banner;
  final _subs = <StreamSubscription>[];

  // Where I dragged my camera preview (its top-left corner); null = the
  // default spot, top right.
  Offset? _previewAt;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    _subs.add(
      widget.calls.reactions.listen((r) {
        if (r.gift == null) return;
        setState(() => _banner = r);
      }),
    );
    _subs.add(
      widget.calls.giftDismissed.listen((_) {
        if (mounted) setState(() => _banner = null);
      }),
    );
    _subs.add(widget.calls.giftErrors.listen(_giftError));
    _subs.add(
      widget.calls.videoDeclined.listen((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.i18n.t('video_declined', {
                'name': widget.calls.peer?.name ?? '',
              }),
            ),
          ),
        );
      }),
    );
    widget.calls.addListener(_maybeAskVideo);
    final fs = context.read<FriendsService>();
    final peer = widget.calls.peer;
    if (peer != null) fs.fetchStatus(peer.id);
    _subs.add(
      fs.events.listen((e) {
        if (!mounted) return;
        final i18n = widget.i18n;
        final String? msg = switch (e['type']) {
          'friend.accepted' => i18n.t('now_friends', {
            'name': (e['friend'] as Map)['display_name'] ?? '',
          }),
          'friend.error' => i18n.error(e['code'] ?? ''),
          _ => null,
        };
        if (msg != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(msg)));
        }
      }),
    );
  }

  bool _askOpen = false;
  // Video: a tap on the picture hides our things, another brings them back.
  bool _chrome = true;

  /// The other person asks to switch to video: ask me (with the price if I
  /// pay it).
  Future<void> _maybeAskVideo() async {
    final calls = widget.calls;
    final ask = calls.videoAsked;
    if (ask == null || _askOpen || !mounted) return;
    _askOpen = true;
    final i18n = widget.i18n;
    final wallet = context.read<WalletService>();
    final name = calls.peer?.name ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.videocam_rounded),
        title: Text(i18n.t('video_request_title', {'name': name})),
        content: Text(
          ask.iPay && ask.rate > 0
              ? i18n.t('video_request_paid', {
                  'amount': wallet.format(ask.rate),
                })
              : i18n.t('video_request_free'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(i18n.t('not_now')),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.videocam_rounded),
            label: Text(i18n.t('turn_on_video')),
          ),
        ],
      ),
    );
    _askOpen = false;
    calls.answerVideo(ok == true);
  }

  /// I ask to switch to video; if I pay, I first see what it will cost.
  Future<void> _askVideo() async {
    final calls = widget.calls;
    final i18n = widget.i18n;
    final name = calls.peer?.name ?? '';
    if (calls.iPay && calls.rate > 0) {
      final wallet = context.read<WalletService>();
      final v = calls.peer?.videoRate ?? 0;
      final price = v > 0 ? v : calls.rate;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.videocam_rounded),
          title: Text(i18n.t('switch_video_title')),
          content: Text(
            i18n.t('switch_video_body_paid', {
              'name': name,
              'amount': wallet.format(price),
            }),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(i18n.t('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(i18n.t('ask')),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    calls.requestVideo();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(i18n.t('video_asked', {'name': name}))),
    );
  }

  @override
  void dispose() {
    widget.calls.removeListener(_maybeAskVideo);
    _tick?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  void _giftError(String code) {
    final i18n = widget.i18n;
    final low = code == 'insufficient_balance';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          low ? i18n.t('gift_insufficient_balance') : i18n.error(code),
        ),
        action: low
            ? SnackBarAction(label: i18n.t('add_money'), onPressed: _openWallet)
            : null,
      ),
    );
  }

  void _openWallet() =>
      Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const WalletScreen()));

  Future<void> _pickGift() async {
    final wallet = context.read<WalletService>();
    final id = await showGiftSheet(context);
    if (id == null || !mounted) return;
    final g = wallet.gift(id);
    if (g != null && wallet.balance < g.price) {
      _giftError('insufficient_balance');
      return;
    }
    widget.calls.sendGift(id);
  }

  Widget _giftBanner(Reaction r) {
    final i18n = widget.i18n;
    final wallet = context.read<WalletService>();
    final g = r.gift!;
    final giftName = '${i18n.t('gift_${g.id}')} ${g.emoji}';
    final title = r.mine
        ? i18n.t('gift_sent_banner', {'gift': giftName})
        : i18n.t('gift_received_banner', {
            'name': widget.calls.peer?.name ?? '',
            'gift': giftName,
          });
    final sub = r.mine
        ? wallet.format(g.price)
        : i18n.t('gift_earn_note', {'amount': wallet.format(r.gift!.price)});
    return Container(
      key: ValueKey(r),
      margin: const EdgeInsets.symmetric(horizontal: 8),
      padding: const EdgeInsets.fromLTRB(10, 10, 18, 10),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xE6FF8A65), Color(0xE6FF5F8F), Color(0xE67C4DFF)],
        ),
        borderRadius: BorderRadius.circular(40),
        boxShadow: [
          BoxShadow(
            color: giftGold.withValues(alpha: 0.35),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: Colors.white24,
              shape: BoxShape.circle,
            ),
            child: Text(g.emoji, style: const TextStyle(fontSize: 28)),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  sub,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ],
            ),
          ),
          if (!r.mine) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: i18n.t('remove_gift'),
              visualDensity: VisualDensity.compact,
              onPressed: widget.calls.dismissGift,
              icon: const Icon(Icons.close_rounded, color: Colors.white),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.i18n, calls = widget.calls;
    final text = Theme.of(context).textTheme;
    final name = calls.peer?.name ?? '';
    final started = calls.startedAt;
    final live = started != null;
    final elapsed = live ? DateTime.now().difference(started).inSeconds : 0;
    final short = MediaQuery.sizeOf(context).height < 720;
    final videoLive = _videoLive(calls);
    final tone = _Tone.of(context);
    // Only a video call can hide them: a voice call has nothing to see.
    final chrome = _chrome || !videoLive;
    Widget fade(Widget child) => IgnorePointer(
      ignoring: !chrome,
      child: AnimatedOpacity(
        opacity: chrome ? 1 : 0,
        duration: const Duration(milliseconds: 250),
        child: child,
      ),
    );

    final body = Column(
      children: [
        const SizedBox(height: 8),
        fade(
          Row(
            children: [
              IconButton(
                tooltip: i18n.t('minimize_call'),
                onPressed: () => Navigator.of(context).maybePop(),
                style: IconButton.styleFrom(backgroundColor: tone.glass),
                icon: Icon(Icons.keyboard_arrow_down_rounded, color: tone.fg),
              ),
              // A paid call: the timer shares a chip with the earnings (or,
              // for the payer, the time left when money runs low).
              Expanded(
                child: Center(
                  child: live && calls.rate > 0
                      ? _PaidMeter(calls: calls, i18n: i18n)
                      : AnimatedContainer(
                          duration: const Duration(milliseconds: 300),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: (live ? AppColors.mint : Colors.amber)
                                .withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.circle,
                                size: 10,
                                color: live ? AppColors.mint : Colors.amber,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                live
                                    ? formatDuration(elapsed)
                                    : i18n.t('connecting'),
                                style: text.labelLarge?.copyWith(
                                  color: tone.fg,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 48),
            ],
          ),
        ),
        // The middle shrinks to fit, so short phones never overflow.
        Expanded(
          child: fade(
            LayoutBuilder(
              // On a video call the face is in the middle: our things go low.
              builder: (context, box) => Align(
                alignment: videoLive
                    ? Alignment.bottomCenter
                    : Alignment.center,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox(
                    width: box.maxWidth,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // The languages they speak float in the spaces beside
                        // the photo (an older server sends only shared ones).
                        if (!videoLive)
                          _LanguageBackdrop(
                            words: [
                              for (final l
                                  in calls.peerLanguages.isNotEmpty
                                      ? calls.peerLanguages
                                      : calls.commonLanguages)
                                i18n.languageName(l),
                            ],
                            width: box.maxWidth,
                            height: live
                                ? (short ? 140 : 200)
                                : (short ? 170 : 230),
                            child: live
                                ? Breathing(
                                    child: GradientAvatar(
                                      name: name,
                                      size: short ? 104 : 150,
                                      imageUrl: calls.peer?.avatarUrl,
                                    ),
                                  )
                                : PulseRings(
                                    size: short ? 170 : 230,
                                    color: AppColors.violet,
                                    child: GradientAvatar(
                                      name: name,
                                      size: short ? 96 : 130,
                                      imageUrl: calls.peer?.avatarUrl,
                                    ),
                                  ),
                          ),
                        SizedBox(height: short ? 14 : 28),
                        Text(
                          name,
                          style: text.headlineMedium?.copyWith(
                            color: tone.fg,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (live &&
                                calls.peer != null &&
                                calls.callId != null)
                              Flexible(
                                child: _FriendChip(
                                  i18n: i18n,
                                  peerName: name,
                                  status:
                                      context
                                          .watch<FriendsService>()
                                          .status[calls.peer!.id] ??
                                      'none',
                                  onTap: () => context
                                      .read<FriendsService>()
                                      .requestInCall(
                                        calls.callId!,
                                        calls.peer!.id,
                                      ),
                                ),
                              ),
                          ],
                        ),
                        if (!videoLive &&
                            (live || calls.iceState.isNotEmpty)) ...[
                          const SizedBox(height: 12),
                          _AudioHealth(calls: calls),
                        ],
                        // Close under "Audio connected", which describes it.
                        SizedBox(
                          height: live || calls.iceState.isNotEmpty
                              ? 6
                              : (short ? 16 : 28),
                        ),
                        if (!videoLive)
                          VoiceWave(
                            active: live && !calls.muted,
                            color: AppColors.rose,
                            bars: 22,
                            height: short ? 28 : 40,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (calls.maxSeconds > 0 && live && chrome) ...[
          const SizedBox(height: 20),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              minHeight: 6,
              value: (elapsed / calls.maxSeconds).clamp(0, 1),
              backgroundColor: tone.line,
              color: AppColors.coral,
            ),
          ),
        ],
        if (live) ...[
          Row(
            children: [
              Expanded(child: ReactionBar(onReact: calls.react)),
              if (context.watch<WalletService>().giftsEnabled) ...[
                const SizedBox(width: 10),
                GiftButton(onPressed: _pickGift),
              ],
            ],
          ),
          SizedBox(height: chrome ? 14 : 8),
        ],
        // Hidden, the bar folds away and the emoji row drops to the bottom.
        AnimatedSize(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
          child: chrome
              ? GlassCard(
                  dark: videoLive,
                  padding: EdgeInsets.symmetric(
                    vertical: short ? 10 : 18,
                    horizontal: 12,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _CallButton(
                        icon: calls.muted
                            ? Icons.mic_off_rounded
                            : Icons.mic_rounded,
                        label: calls.muted ? i18n.t('unmute') : i18n.t('mute'),
                        active: calls.muted,
                        onTap: calls.toggleMute,
                      ),
                      if (calls.video)
                        _CallButton(
                          icon: calls.cameraOn
                              ? Icons.videocam_rounded
                              : Icons.videocam_off_rounded,
                          label: i18n.t(
                            calls.cameraOn ? 'camera_off' : 'camera_on',
                          ),
                          active: !calls.cameraOn,
                          onTap: calls.toggleCamera,
                        ),
                      _CallButton(
                        icon: Icons.call_end_rounded,
                        label: i18n.t('end_call'),
                        danger: true,
                        onTap: calls.hangUp,
                      ),
                      if (!calls.video &&
                          (calls.canSwitchToVideo || calls.videoAsking))
                        _CallButton(
                          icon: calls.videoAsking
                              ? Icons.hourglass_top_rounded
                              : Icons.videocam_outlined,
                          label: i18n.t(
                            calls.videoAsking ? 'video_asking' : 'video',
                          ),
                          active: calls.videoAsking,
                          onTap: calls.videoAsking ? () {} : _askVideo,
                        ),
                      if (!kIsWeb)
                        _CallButton(
                          icon: calls.speaker
                              ? Icons.volume_up_rounded
                              : Icons.volume_down_rounded,
                          label: i18n.t('speaker'),
                          active: calls.speaker,
                          onTap: calls.toggleSpeaker,
                        ),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
    final local = calls.localVideo;
    final previewW = short ? 84.0 : 100.0, previewH = short ? 112.0 : 136.0;
    return GestureDetector(
      // Buttons win their own taps; only the bare picture toggles.
      behavior: HitTestBehavior.opaque,
      onTap: videoLive ? () => setState(() => _chrome = !_chrome) : null,
      child: LayoutBuilder(
        builder: (context, box) {
          // Kept fully on screen, also after a rotation or resize.
          Offset clamp(Offset o) => Offset(
            o.dx.clamp(0, math.max(0, box.maxWidth - previewW)),
            o.dy.clamp(0, math.max(0, box.maxHeight - previewH)),
          );
          final at = clamp(_previewAt ?? Offset(box.maxWidth - previewW, 56));
          return Stack(
            children: [
              body,
              // Video call: my camera, small (mirrored like a mirror), top right
              // until dragged anywhere, with the switch-camera button in its corner.
              if (calls.video && local != null)
                Positioned(
                  left: at.dx,
                  top: at.dy,
                  child: GestureDetector(
                    onTap: kIsWeb ? null : calls.switchCamera,
                    onPanUpdate: (d) =>
                        setState(() => _previewAt = clamp(at + d.delta)),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        width: previewW,
                        height: previewH,
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          border: Border.all(color: Colors.white24),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            calls.cameraOn
                                ? RTCVideoView(
                                    local,
                                    mirror: calls.frontCamera,
                                    objectFit: RTCVideoViewObjectFit
                                        .RTCVideoViewObjectFitCover,
                                  )
                                : const Icon(
                                    Icons.videocam_off_rounded,
                                    color: Colors.white54,
                                  ),
                            // Browsers pick the camera themselves.
                            if (!kIsWeb && calls.cameraOn)
                              Positioned(
                                right: 6,
                                bottom: 6,
                                child: Tooltip(
                                  message: i18n.t('flip_camera'),
                                  child: Material(
                                    color: Colors.black.withValues(alpha: 0.45),
                                    shape: const CircleBorder(),
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: calls.switchCamera,
                                      child: const Padding(
                                        padding: EdgeInsets.all(6),
                                        child: Icon(
                                          Icons.cameraswitch_rounded,
                                          color: Colors.white,
                                          size: 18,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned.fill(child: ReactionLayer(reactions: calls.reactions)),
              Positioned(
                top: 52,
                left: 0,
                right: 0,
                child: Center(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 350),
                    transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                        position: Tween(
                          begin: const Offset(0, -0.4),
                          end: Offset.zero,
                        ).animate(a),
                        child: child,
                      ),
                    ),
                    child: _banner == null
                        ? const SizedBox.shrink()
                        : _giftBanner(_banner!),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CallButton extends StatelessWidget {
  const _CallButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.active = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger, active;

  @override
  Widget build(BuildContext context) {
    const size = 60.0;
    final tone = _Tone.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: danger
                  ? const LinearGradient(
                      colors: [Color(0xFFFF5252), Color(0xFFD50000)],
                    )
                  : null,
              color: danger ? null : (active ? tone.fg : tone.glass),
              boxShadow: danger
                  ? [
                      BoxShadow(
                        color: Colors.red.withValues(alpha: 0.5),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ]
                  : null,
            ),
            child: Icon(
              icon,
              color: danger
                  ? Colors.white
                  : (active
                        ? (tone.onVideo ? AppColors.night : Colors.white)
                        : tone.fg),
              size: 26,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            color: tone.soft,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _GlassPillButton extends StatelessWidget {
  const _GlassPillButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: GlassCard(
      dark: _Tone.of(context).onVideo,
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: _Tone.of(context).fg),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              color: _Tone.of(context).fg,
              fontWeight: FontWeight.w600,
              fontSize: 16,
            ),
          ),
        ],
      ),
    ),
  );
}

class _Ended extends StatelessWidget {
  const _Ended({super.key, required this.i18n, required this.calls});
  final I18n i18n;
  final CallService calls;

  Future<void> _report(BuildContext context) async {
    final session = context.read<Session>();
    final messenger = ScaffoldMessenger.of(context);
    final peer = calls.peer!;
    final callId = calls.callId;
    final reason = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (r, icon) in [
                ('abuse', Icons.report_rounded),
                ('spam', Icons.campaign_rounded),
                ('underage', Icons.child_care_rounded),
                ('other', Icons.more_horiz_rounded),
              ])
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: Icon(icon, color: AppColors.rose),
                  title: Text(i18n.t('report_reason_$r')),
                  onTap: () => Navigator.pop(ctx, r),
                ),
            ],
          ),
        ),
      ),
    );
    if (reason == null) return;
    try {
      await session.report(peer.id, reason, callId);
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('report_sent'))));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  /// Rings them again, with their current rates (they may have changed, and
  /// a call they made to me carried no rates of theirs).
  Future<void> _callAgain(BuildContext context) async {
    final last = calls.peer!;
    final video = calls.video;
    var peer = last;
    try {
      final p = await StoriesApi(context.read<Session>().api).profile(last.id);
      peer = Peer.full(
        p.id,
        p.name,
        p.gender,
        p.avatarUrl,
        rate: p.rate,
        videoCalls: p.videoCalls,
        videoRate: p.videoRate,
      );
    } catch (_) {}
    if (!context.mounted) return;
    startDirectCall(context, peer, video: video && peer.videoCalls);
  }

  Future<void> _block(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<Session>().block(calls.peer!.id);
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('blocked'))));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = calls.peer?.name ?? '';
    final text = Theme.of(context).textTheme;
    final wallet = context.read<WalletService>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Spacer(),
        Center(
          child: GradientAvatar(
            name: name,
            size: 110,
            imageUrl: calls.peer?.avatarUrl,
          ),
        ),
        const SizedBox(height: 24),
        Text(
          calls.lastReason == 'balance_exhausted' && calls.rate > 0
              ? i18n.t(
                  calls.iPay ? 'ended_no_money_payer' : 'ended_no_money_host',
                )
              : calls.endedByMe || name.isEmpty
              ? i18n.t('call_ended')
              : i18n.t('peer_left', {'name': name}),
          textAlign: TextAlign.center,
          style: _title(context),
        ),
        const SizedBox(height: 18),
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
            decoration: BoxDecoration(
              gradient: AppColors.brand,
              borderRadius: BorderRadius.circular(30),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.timer_rounded, color: Colors.white),
                const SizedBox(width: 8),
                Text(
                  formatDuration(calls.lastDuration),
                  style: text.titleLarge?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (calls.lastTalkMinutes > 0) ...[
          const SizedBox(height: 16),
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.mint.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: AppColors.mint.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.payments_rounded, color: AppColors.mint),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      calls.lastTalkEarned > 0
                          ? i18n.t('talk_earned', {
                              'amount': wallet.format(calls.lastTalkEarned),
                              'n': '${calls.lastTalkMinutes}',
                            })
                          : i18n.t('talk_spent', {
                              'amount': wallet.format(calls.lastTalkSpent),
                              'n': '${calls.lastTalkMinutes}',
                            }),
                      style: TextStyle(
                        color: _Tone.of(context).fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (calls.lastGiftsEarned > 0 || calls.lastGiftsSent > 0) ...[
          const SizedBox(height: 16),
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: giftGold.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: giftGold.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.card_giftcard_rounded, color: giftGold),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      calls.lastGiftsEarned > 0
                          ? i18n.t('gifts_earned_summary', {
                              'amount': wallet.format(calls.lastGiftsEarned),
                            })
                          : i18n.t('gifts_spent_summary', {
                              'count': calls.lastGiftsSent,
                              'amount': wallet.format(calls.lastGiftsSpent),
                            }),
                      style: TextStyle(
                        color: _Tone.of(context).fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 32),
        if (calls.peer != null)
          Row(
            children: [
              Expanded(
                child: _GlassPillButton(
                  icon: Icons.block_rounded,
                  label: i18n.t('block'),
                  onTap: () => _block(context),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _GlassPillButton(
                  icon: Icons.flag_rounded,
                  label: i18n.t('report'),
                  onTap: () => _report(context),
                ),
              ),
            ],
          ),
        const Spacer(),
        // A direct call rings the same person again (video if it was one);
        // a stranger call searches again.
        calls.directCall && calls.peer != null
            ? GradientButton(
                label: i18n.t('call_again'),
                icon: calls.video ? Icons.videocam_rounded : Icons.call_rounded,
                onPressed: () => _callAgain(context),
              )
            : GradientButton(
                label: i18n.t('find_someone'),
                icon: Icons.refresh_rounded,
                onPressed: () => _again(calls),
              ),
        const SizedBox(height: 10),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            i18n.t('back_home'),
            style: TextStyle(color: _Tone.of(context).soft),
          ),
        ),
      ],
    );
  }
}

void _again(CallService calls) {
  final prefs = calls.lastPrefs;
  if (prefs != null) calls.findMatch(prefs);
}

class _Message extends StatelessWidget {
  const _Message({
    super.key,
    required this.i18n,
    required this.icon,
    required this.text,
    required this.retry,
  });
  final I18n i18n;
  final IconData icon;
  final String text;
  final bool retry;

  @override
  Widget build(BuildContext context) {
    final calls = context.read<CallService>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Spacer(),
        Center(
          child: Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: _Tone.of(context).glass,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 56, color: AppColors.rose),
          ),
        ),
        const SizedBox(height: 28),
        Text(text, textAlign: TextAlign.center, style: _title(context)),
        const Spacer(),
        if (retry) ...[
          GradientButton(
            label: i18n.t('try_again'),
            icon: Icons.refresh_rounded,
            onPressed: () => _again(calls),
          ),
          const SizedBox(height: 10),
        ],
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            i18n.t('back_home'),
            style: TextStyle(color: _Tone.of(context).soft),
          ),
        ),
      ],
    );
  }
}

/// Small line under the name: is the other person's audio actually arriving?
class _AudioHealth extends StatelessWidget {
  const _AudioHealth({required this.calls});
  final CallService calls;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final ok = calls.audioFlowing;
    final label = i18n.t(
      ok
          ? 'audio_connected'
          : (calls.bytesIn == 0 ? 'audio_waiting' : 'audio_paused'),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          ok ? Icons.graphic_eq_rounded : Icons.hourglass_empty_rounded,
          size: 14,
          color: ok ? AppColors.mint : Colors.amber,
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: _Tone.of(context).soft),
        ),
      ],
    );
  }
}

/// "Add friend" during a call. Both people must agree: the other person sees
/// "wants to be your friend" and accepts with the same button.
class _FriendChip extends StatelessWidget {
  const _FriendChip({
    required this.i18n,
    required this.peerName,
    required this.status,
    required this.onTap,
  });
  final I18n i18n;
  final String peerName;
  final String status; // none | outgoing | incoming | friends
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (
      IconData icon,
      String label,
      bool enabled,
      bool highlight,
    ) = switch (status) {
      'friends' => (
        Icons.how_to_reg_rounded,
        i18n.t('friends_badge'),
        false,
        false,
      ),
      'outgoing' => (
        Icons.hourglass_top_rounded,
        i18n.t('friend_requested'),
        false,
        false,
      ),
      'incoming' => (
        Icons.person_add_alt_1_rounded,
        '${i18n.t('friend_request_banner', {'name': peerName})} · ${i18n.t('accept')}',
        true,
        true,
      ),
      _ => (Icons.person_add_alt_1_rounded, i18n.t('add_friend'), true, false),
    };
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: _Pill(
        key: ValueKey(status),
        icon: icon,
        label: label,
        color: status == 'friends' ? AppColors.mint : _Tone.of(context).fg,
        highlight: highlight,
        onTap: enabled ? onTap : null,
      ),
    );
  }
}

/// A rounded label on the call screen (shared language, friend status):
/// all of them the same height and style.
class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.icon,
    required this.label,
    this.color,
    this.highlight = false,
    this.onTap,
  });
  final IconData icon;
  final String label;
  final Color? color; // default: the screen's secondary text color
  final bool highlight;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tone = _Tone.of(context);
    final color = this.color ?? tone.soft;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Ink(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            gradient: highlight ? AppColors.brand : null,
            color: highlight ? null : tone.glass,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: highlight
                  ? Colors.transparent
                  : color.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: highlight ? Colors.white : color),
              const SizedBox(width: 6),
              Flexible(
                child: _Marquee(
                  text: label,
                  style: TextStyle(
                    color: highlight ? Colors.white : color,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Words (the languages both people speak) drifting faintly in the spaces
/// left and right of the photo, behind it.
class _LanguageBackdrop extends StatefulWidget {
  const _LanguageBackdrop({
    required this.words,
    required this.width,
    required this.height,
    required this.child,
  });
  final List<String> words;
  final double width, height;
  final Widget child;

  @override
  State<_LanguageBackdrop> createState() => _LanguageBackdropState();
}

class _LanguageBackdropState extends State<_LanguageBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 7),
  )..repeat();

  // Slots beside the photo: (left side?, height fraction, size, tilt).
  // The first six are used for up to six languages (repeating fewer); more
  // languages use all eight, so up to eight are shown.
  static const _slots = [
    (true, 0.12, 26.0, -0.10),
    (false, 0.22, 22.0, 0.08),
    (true, 0.52, 20.0, 0.06),
    (false, 0.60, 28.0, -0.07),
    (true, 0.88, 23.0, 0.09),
    (false, 0.92, 19.0, -0.05),
    (true, 0.32, 17.0, 0.04),
    (false, 0.41, 18.0, -0.09),
  ];

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final words = widget.words;
    final side = widget.width * 0.30; // each side's band, under the photo edge
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          if (words.isNotEmpty)
            for (var i = 0; i < (words.length > 6 ? _slots.length : 6); i++)
              _word(i, words[i % words.length], side),
          widget.child,
        ],
      ),
    );
  }

  Widget _word(int i, String word, double side) {
    final (left, y, size, tilt) = _slots[i];
    final color = i.isEven
        ? AppColors.violet.withValues(alpha: 0.18)
        : AppColors.rose.withValues(alpha: 0.30);
    return Positioned(
      left: left ? 6 : null,
      right: left ? null : 6,
      top: widget.height * y - size,
      width: side,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, child) => Transform.translate(
          offset: Offset(0, math.sin(_c.value * 2 * math.pi + i * 1.3) * 5),
          child: child,
        ),
        child: Transform.rotate(
          angle: tilt,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: left ? Alignment.centerLeft : Alignment.centerRight,
            child: Text(
              word,
              maxLines: 1,
              style: TextStyle(
                color: color,
                fontSize: size,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One line of text that, when it doesn't fit, scrolls right to left in a
/// loop (a ticker) instead of being cut off.
class _Marquee extends StatefulWidget {
  const _Marquee({required this.text, required this.style});
  final String text;
  final TextStyle style;

  @override
  State<_Marquee> createState() => _MarqueeState();
}

class _MarqueeState extends State<_Marquee>
    with SingleTickerProviderStateMixin {
  static const _gap = 40.0;
  static const _speed = 30.0; // logical px per second
  late final AnimationController _c = AnimationController(vsync: this);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final tp = TextPainter(
        text: TextSpan(text: widget.text, style: widget.style),
        maxLines: 1,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final w = tp.width, h = tp.height;
      tp.dispose();
      if (w <= box.maxWidth) {
        if (_c.isAnimating) _c.stop();
        return Text(widget.text, maxLines: 1, style: widget.style);
      }
      final cycle = w + _gap;
      final d = Duration(milliseconds: (cycle / _speed * 1000).round());
      if (_c.duration != d || !_c.isAnimating) {
        _c.duration = d;
        _c.repeat();
      }
      final line = Text(
        widget.text,
        maxLines: 1,
        softWrap: false,
        style: widget.style,
      );
      return SizedBox(
        width: box.maxWidth,
        height: h,
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, _) => OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: 0,
              maxWidth: double.infinity,
              child: Transform.translate(
                offset: Offset(-_c.value * cycle, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    line,
                    const SizedBox(width: _gap),
                    line,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Paid call: what it costs me and how long my money lasts, or what I've
/// earned so far. Warns the payer in the last minute, with a way to top up.
class _PaidMeter extends StatefulWidget {
  const _PaidMeter({required this.calls, required this.i18n});
  final CallService calls;
  final I18n i18n;

  @override
  State<_PaidMeter> createState() => _PaidMeterState();
}

class _PaidMeterState extends State<_PaidMeter> {
  late final Timer _tick;

  /// Warn the payer when less than this much talk time is left.
  static const _warnAt = 5 * 60;

  void _addMoney() =>
      Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const WalletScreen()));

  /// The open warning, closed when the next minute's one replaces it.
  BuildContext? _warning;

  @override
  void deactivate() {
    // The call ended: take the warning down too (not mid-build).
    WidgetsBinding.instance.addPostFrameCallback((_) => _closeWarning());
    super.deactivate();
  }

  void _closeWarning() {
    final w = _warning;
    _warning = null;
    if (w != null && w.mounted) Navigator.of(w).pop();
  }

  Future<void> _warn(int minutes) async {
    final i18n = widget.i18n;
    _closeWarning();
    final add = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        _warning = ctx;
        return AlertDialog(
          icon: const Icon(
            Icons.hourglass_bottom_rounded,
            color: AppColors.coral,
          ),
          title: Text(i18n.t('low_balance_title')),
          content: Text(i18n.t('low_balance_body', {'minutes': '$minutes'})),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(i18n.t('later')),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.add_rounded),
              label: Text(i18n.t('add_money')),
            ),
          ],
        );
      },
    );
    if (add == true && mounted) _addMoney();
  }

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final calls = widget.calls, i18n = widget.i18n;
    final wallet = context.watch<WalletService>();
    final left = calls.secondsLeft;
    final started = calls.startedAt;
    final elapsed = started == null
        ? 0
        : DateTime.now().difference(started).inSeconds;
    const tabular = [FontFeature.tabularFigures()];
    final tone = _Tone.of(context);
    final style = TextStyle(
      color: tone.fg,
      fontWeight: FontWeight.w600,
      fontFeatures: tabular,
    );
    Widget divider() => Container(
      width: 1,
      height: 16,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      color: tone.line,
    );

    // Both people see the call time here. The receiver also sees what they've
    // earned (not the rate). The payer sees nothing about money until it runs
    // low: under 5 minutes a popup says so each minute, and the time left and
    // "Add money" join the chip.
    var color = AppColors.mint;
    final parts = <Widget>[
      Icon(Icons.timer_outlined, size: 18, color: color),
      const SizedBox(width: 6),
      Text(formatDuration(elapsed), style: style),
    ];
    var lowNow = false;
    if (calls.iPay) {
      if (left != null && left < _warnAt) {
        lowNow = true;
        final minutes = (left / 60).ceil().clamp(1, 5);
        final warned = calls.lowBalanceWarnedAt;
        if (warned == 0 || minutes < warned) {
          calls.lowBalanceWarnedAt = minutes;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _warn(minutes);
          });
        } else if (minutes > warned) {
          calls.lowBalanceWarnedAt = minutes; // topped up: warn again from here
        }
        color = left < 60 ? AppColors.coral : const Color(0xFFFFC94D);
        parts
          ..[0] = Icon(Icons.timer_outlined, size: 18, color: color)
          ..addAll([
            divider(),
            Icon(Icons.hourglass_bottom_rounded, size: 18, color: color),
            const SizedBox(width: 6),
            Text(
              i18n.t('time_left', {
                'left': formatDuration(left.clamp(0, 1 << 30)),
              }),
              style: style,
            ),
          ]);
      }
    } else {
      parts.addAll([
        divider(),
        Icon(Icons.savings_rounded, size: 18, color: color),
        const SizedBox(width: 6),
        Text(
          i18n.t('earned_amount', {'amount': wallet.format(calls.earned)}),
          style: style,
        ),
      ]);
    }
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withValues(alpha: 0.45)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: parts),
        ),
        if (lowNow)
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.coral,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: _addMoney,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(i18n.t('add_money')),
          ),
      ],
    );
  }
}

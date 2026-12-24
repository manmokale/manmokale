import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/call_screen.dart';
import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/tab_title.dart';
import '../services/wallet.dart';
import '../theme.dart';
import 'fancy.dart';

/// Opens and tracks the call screen so a call can be minimized while the
/// person explores the app.
class CallUi {
  static final navigatorKey = GlobalKey<NavigatorState>();

  /// Whether the call screen is on screen.
  static final visible = ValueNotifier<bool>(false);
  static int _screens = 0;

  /// Called by the call screen as it mounts and unmounts. Those happen while
  /// the widget tree is locked, where a rebuild request is lost: so the
  /// change lands after the frame, and a frame is asked for.
  static void shown() => _set(++_screens);
  static void hidden() => _set(--_screens);
  static void _set(int _) {
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) => visible.value = _screens > 0);
    binding.scheduleFrame();
  }

  static Future<void> open() async {
    final nav = navigatorKey.currentState;
    if (nav == null || _screens > 0) return;
    await nav.push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 400),
        pageBuilder: (_, _, _) => const CallScreen(),
        transitionsBuilder: (_, a, _, child) => FadeTransition(
          opacity: a,
          child: ScaleTransition(
            scale: Tween(begin: 1.06, end: 1.0).animate(a),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Wraps the whole app: while a call is minimized, a "return to call" bar
/// sits above every screen; when that call ends, the call screen comes back
/// to show the summary.
class CallOverlay extends StatefulWidget {
  const CallOverlay({super.key, required this.child});
  final Widget child;

  @override
  State<CallOverlay> createState() => _CallOverlayState();
}

class _CallOverlayState extends State<CallOverlay> {
  CallPhase _last = CallPhase.idle;
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  bool _live(CallPhase p) =>
      p == CallPhase.ringing ||
      p == CallPhase.connecting ||
      p == CallPhase.inCall;

  @override
  Widget build(BuildContext context) {
    final calls = context.watch<CallService>();
    final phase = calls.phase;
    if (_live(_last) && phase == CallPhase.ended && !CallUi.visible.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) => CallUi.open());
    }
    _last = phase;

    final ring = calls.incoming;
    return Stack(
      children: [
        _withBar(calls, phase),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              transitionBuilder: (child, a) => SlideTransition(
                position: Tween(
                  begin: const Offset(0, -1),
                  end: Offset.zero,
                ).animate(a),
                child: FadeTransition(opacity: a, child: child),
              ),
              child: ring == null
                  ? const SizedBox.shrink()
                  : _IncomingCard(key: ValueKey(ring.id), ring: ring),
            ),
          ),
        ),
      ],
    );
  }

  Widget _withBar(CallService calls, CallPhase phase) {
    return ValueListenableBuilder<bool>(
      valueListenable: CallUi.visible,
      builder: (context, visible, _) {
        final show = _live(phase) && !visible;
        _tick?.cancel();
        if (show) {
          _tick = Timer.periodic(
            const Duration(seconds: 1),
            (_) => mounted ? setState(() {}) : null,
          );
        }
        if (!show) return widget.child;
        final top = MediaQuery.paddingOf(context).top;
        return Column(
          children: [
            _Bar(calls: calls, topPadding: top),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: widget.child,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.calls, required this.topPadding});
  final CallService calls;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final started = calls.startedAt;
    final label = calls.phase == CallPhase.ringing
        ? i18n.t('ringing')
        : started == null
        ? i18n.t('connecting')
        : formatDuration(DateTime.now().difference(started).inSeconds);
    return Material(
      child: InkWell(
        onTap: CallUi.open,
        child: Ink(
          decoration: const BoxDecoration(gradient: AppColors.brand),
          padding: EdgeInsets.fromLTRB(12, topPadding + 6, 6, 6),
          child: Row(
            children: [
              GradientAvatar(
                name: calls.peer?.name ?? '',
                size: 34,
                ring: false,
                imageUrl: calls.peer?.avatarUrl,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      calls.peer?.name ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    Text(
                      '${i18n.t('return_to_call')} · $label',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              // No tooltips up here: this bar sits above the navigator,
              // which has the only Overlay; a tooltip on hover throws and
              // the click is lost.
              Semantics(
                label: calls.muted ? i18n.t('unmute') : i18n.t('mute'),
                button: true,
                child: IconButton(
                  onPressed: calls.toggleMute,
                  icon: Icon(
                    calls.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                    color: Colors.white,
                  ),
                ),
              ),
              Semantics(
                label: i18n.t('end_call'),
                button: true,
                child: IconButton(
                  onPressed: calls.hangUp,
                  style: IconButton.styleFrom(
                    backgroundColor: const Color(0xFFE53935),
                  ),
                  icon: const Icon(Icons.call_end_rounded, color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A friend is calling: shown over every screen until answered or gone.
/// While it's up, the browser tab's title flashes too.
class _IncomingCard extends StatefulWidget {
  const _IncomingCard({super.key, required this.ring});
  final IncomingRing ring;

  @override
  State<_IncomingCard> createState() => _IncomingCardState();
}

class _IncomingCardState extends State<_IncomingCard> {
  late final int _title;

  @override
  void initState() {
    super.initState();
    final i18n = context.read<I18n>();
    _title = TabTitle.flash(
      '📞 ${i18n.t('incoming_call', {'name': widget.ring.from.name})}',
    );
  }

  @override
  void dispose() {
    TabTitle.stop(_title);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wallet = context.watch<WalletService>();
    final ring = widget.ring;
    final i18n = context.watch<I18n>();
    final calls = context.read<CallService>();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Material(
            color: AppColors.night,
            elevation: 12,
            shadowColor: Colors.black54,
            borderRadius: BorderRadius.circular(22),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
              child: Row(
                children: [
                  PulseRings(
                    size: 64,
                    child: GradientAvatar(
                      name: ring.from.name,
                      size: 44,
                      ring: false,
                      imageUrl: ring.from.avatarUrl,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          ring.rate > 0
                              ? i18n.t(
                                  ring.video
                                      ? 'incoming_video_paid'
                                      : 'incoming_paid',
                                  {'amount': wallet.format(ring.rate)},
                                )
                              : i18n.t(
                                  ring.video
                                      ? 'video_call'
                                      : (ring.friend
                                            ? 'friend_call'
                                            : 'people'),
                                ),
                          style: TextStyle(
                            color: ring.rate > 0
                                ? const Color(0xFFFFE082)
                                : Colors.white70,
                            fontSize: 12,
                            fontWeight: ring.rate > 0 ? FontWeight.w700 : null,
                          ),
                        ),
                        Text(
                          i18n.t('incoming_call', {'name': ring.from.name}),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _RoundAction(
                    tooltip: i18n.t('decline'),
                    color: const Color(0xFFE53935),
                    icon: Icons.call_end_rounded,
                    onTap: calls.declineIncoming,
                  ),
                  const SizedBox(width: 10),
                  _RoundAction(
                    tooltip: i18n.t('accept'),
                    color: const Color(0xFF22C55E),
                    icon: ring.video
                        ? Icons.videocam_rounded
                        : Icons.call_rounded,
                    onTap: () {
                      calls.acceptIncoming();
                      CallUi.open();
                    },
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

class _RoundAction extends StatelessWidget {
  const _RoundAction({
    required this.tooltip,
    required this.color,
    required this.icon,
    required this.onTap,
  });
  final String tooltip;
  final Color color;
  final IconData icon;
  final VoidCallback onTap;

  @override
  // A label, not a tooltip: this card is above the navigator's Overlay
  // (see _Bar).
  Widget build(BuildContext context) => Semantics(
    label: tooltip,
    button: true,
    child: IconButton(
      onPressed: onTap,
      style: IconButton.styleFrom(
        backgroundColor: color,
        fixedSize: const Size(48, 48),
      ),
      icon: Icon(icon, color: Colors.white),
    ),
  );
}

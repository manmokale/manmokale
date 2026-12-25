import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/wallet.dart';
import '../services/updater.dart';
import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/presence.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/call_overlay.dart';
import '../widgets/fancy.dart';
import '../widgets/online_badge.dart';
import '../widgets/new_people.dart';
import '../widgets/recent_calls.dart';
import '../widgets/top_bar.dart';
import '../widgets/people_section.dart';
import '../widgets/take_calls_chip.dart';

/// The Home page inside HomeShell (which draws the top bar).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _want = 'any';
  bool _nearby = false;
  late List<String> _langs;
  final _people = GlobalKey<PeopleSectionState>();
  final _recent = GlobalKey<RecentCallsRowState>();
  final _new = GlobalKey<NewPeopleRowState>();
  final _suggested = GlobalKey<NewPeopleRowState>();

  static const _nearbyKm = 50.0;

  @override
  void initState() {
    super.initState();
    _langs = List.of(context.read<Session>().me!.languages);
    context.read<Session>().shareLocation();
    context.read<WalletService>().refresh().catchError((_) {});
    // The online count and my "take calls" setting show at the top: fetch
    // them now (the socket's first push can lag), retrying a failed load.
    context.read<Presence>().refresh();
    _loadFriends();
    final calls = context.read<CallService>();
    _updates = Updater.watch(() => mounted && !calls.busy && !_opening);
  }

  Timer? _updates;

  Future<void> _loadFriends([int attempt = 0]) async {
    try {
      await context.read<FriendsService>().refresh();
    } catch (_) {
      if (!mounted || attempt >= 4) return;
      await Future.delayed(Duration(seconds: 2 << attempt));
      if (mounted) _loadFriends(attempt + 1);
    }
  }

  @override
  void dispose() {
    _updates?.cancel();
    super.dispose();
  }

  bool _opening = false; // guards against double taps opening two call screens

  /// Swipe down: load a newer app version if one is deployed, otherwise
  /// refresh the profile, online count and app texts.
  Future<void> _refresh() async {
    final session = context.read<Session>();
    final presence = context.read<Presence>();
    final wallet = context.read<WalletService>();
    final friends = context.read<FriendsService>();
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    if (await Updater.reloadIfStale()) return;
    try {
      await Future.wait([
        session.refresh(),
        presence.refresh(),
        wallet.refresh(),
        friends.refresh(),
        i18n.refresh(),
        ?_people.currentState?.reload(reorder: true),
        ?_recent.currentState?.reload(),
        ?_new.currentState?.reload(),
        ?_suggested.currentState?.reload(),
      ]);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  Future<void> _find() async {
    if (_opening) return;
    _opening = true;
    try {
      await _openCall();
    } finally {
      _opening = false;
    }
  }

  Future<void> _openCall() async {
    final i18n = context.read<I18n>();
    final calls = context.read<CallService>();
    final messenger = ScaffoldMessenger.of(context);
    // A call is minimized: go back to it rather than starting another.
    if (calls.busy) return CallUi.open();
    // A tab left open across a deploy would call with old code: reload first.
    if (await Updater.reloadIfStale()) return;
    // On web the browser asks for the mic itself when the call starts.
    if (!kIsWeb && !await Permission.microphone.request().isGranted) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('mic_permission'))));
      return;
    }
    calls.findMatch(
      MatchPrefs(
        want: _want,
        languages: _langs,
        maxDistanceKm: _nearby ? _nearbyKm : 0,
      ),
    );
    await CallUi.open();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final me = context.watch<Session>().me!;
    final text = Theme.of(context).textTheme;
    // Keep the selection valid if the profile's languages changed.
    _langs.removeWhere((l) => !me.languages.contains(l));
    if (_langs.isEmpty) _langs = List.of(me.languages);

    final prefs = GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionLabel(i18n.t('talk_to')),
          Row(
            children: [
              for (final (w, icon, grad) in [
                ('female', Icons.face_3_rounded, AppColors.brand),
                (
                  'male',
                  Icons.face_6_rounded,
                  const LinearGradient(
                    colors: [AppColors.violet, Color(0xFF40C4FF)],
                  ),
                ),
                ('any', Icons.diversity_3_rounded, AppColors.warm),
              ]) ...[
                Expanded(
                  child: ChoiceTile(
                    label: i18n.t('want_$w'),
                    icon: icon,
                    gradient: grad,
                    selected: _want == w,
                    onTap: () => setState(() => _want = w),
                  ),
                ),
                if (w != 'any') const SizedBox(width: 10),
              ],
            ],
          ),
          const SizedBox(height: 22),
          SectionLabel(i18n.t('talk_in')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final code in me.languages)
                FilterChip(
                  label: Text(i18n.languageName(code)),
                  // No invisible 48px touch padding: wrapped rows sit as
                  // close as the chips in a row.
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selected: _langs.contains(code),
                  onSelected: (on) => setState(() {
                    if (on) {
                      _langs.add(code);
                    } else if (_langs.length > 1) {
                      _langs.remove(code);
                    }
                  }),
                ),
            ],
          ),
          const SizedBox(height: 22),
          SectionLabel(i18n.t('distance')),
          _DistanceToggle(
            nearby: _nearby,
            nearbyLabel: i18n.t('nearby'),
            anywhereLabel: i18n.t('anywhere'),
            onChanged: (v) => setState(() => _nearby = v),
          ),
        ],
      ),
    );
    final find = _PulsingGlow(
      child: GradientButton(
        label: i18n.t('find_someone'),
        icon: Icons.call_rounded,
        height: 64,
        onPressed: _find,
      ),
    );
    // One row always: on phones the pills show only icons and numbers, and a
    // tap explains them.
    final narrow = MediaQuery.sizeOf(context).width < 430;
    final online = Align(
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OnlineBadge(compact: narrow),
          const SizedBox(width: 10),
          TakeCallsChip(compact: narrow),
        ],
      ),
    );

    final wide = MediaQuery.sizeOf(context).width >= kWideLayout;
    final Widget body = wide
        // Desktop: the call side on the left, who to talk to on the right.
        ? Frame(
            padding: EdgeInsets.zero,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: kSideWidth,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          online,
                          const SizedBox(height: 16),
                          _hero(i18n, text),
                          RecentCallsRow(key: _recent),
                        ],
                      ),
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [prefs, const SizedBox(height: 28), find],
                      ),
                    ),
                  ],
                ),
                SuggestedPeople(rowKey: _suggested),
                NewPeopleRow(key: _new),
                PeopleSection(key: _people, wide: true),
              ],
            ),
          )
        : Frame(
            maxWidth: kColumnWidth,
            padding: EdgeInsets.zero,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                online,
                const SizedBox(height: 16),
                _hero(i18n, text),
                const SizedBox(height: 22),
                prefs,
                const SizedBox(height: 28),
                find,
                RecentCallsRow(key: _recent),
                SuggestedPeople(rowKey: _suggested),
                NewPeopleRow(key: _new),
                PeopleSection(key: _people),
              ],
            ),
          );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        onRefresh: _refresh,
        // Near the end of the page: the next page of people.
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.metrics.axis == Axis.vertical &&
                n.metrics.extentAfter < 600) {
              _people.currentState?.loadMore();
            }
            return false;
          },
          child: body,
        ),
      ),
    );
  }

  Widget _hero(I18n i18n, TextTheme text) => Container(
    padding: const EdgeInsets.all(22),
    decoration: BoxDecoration(
      gradient: AppColors.brand,
      borderRadius: BorderRadius.circular(28),
      boxShadow: [
        BoxShadow(
          color: AppColors.violet.withValues(alpha: 0.3),
          blurRadius: 30,
          offset: const Offset(0, 14),
        ),
      ],
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.t('home_title'),
                style: text.headlineSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              const VoiceWave(bars: 14, height: 26),
            ],
          ),
        ),
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.18),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.headset_mic_rounded,
            color: Colors.white,
            size: 32,
          ),
        ),
      ],
    ),
  );
}

class _DistanceToggle extends StatelessWidget {
  const _DistanceToggle({
    required this.nearby,
    required this.nearbyLabel,
    required this.anywhereLabel,
    required this.onChanged,
  });
  final bool nearby;
  final String nearbyLabel, anywhereLabel;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 52,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.violet.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(26),
      ),
      child: Stack(
        children: [
          AnimatedAlign(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            alignment: nearby ? Alignment.centerLeft : Alignment.centerRight,
            child: FractionallySizedBox(
              widthFactor: 0.5,
              child: Container(
                decoration: BoxDecoration(
                  gradient: AppColors.brand,
                  borderRadius: BorderRadius.circular(22),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: Row(
              children: [
                for (final (v, icon, label) in [
                  (true, Icons.near_me_rounded, nearbyLabel),
                  (false, Icons.public_rounded, anywhereLabel),
                ])
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onChanged(v),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            icon,
                            size: 18,
                            color: nearby == v ? Colors.white : AppColors.muted,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            label,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: nearby == v
                                  ? Colors.white
                                  : AppColors.muted,
                            ),
                          ),
                        ],
                      ),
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

/// Soft breathing glow behind the main call-to-action.
class _PulsingGlow extends StatefulWidget {
  const _PulsingGlow({required this.child});
  final Widget child;

  @override
  State<_PulsingGlow> createState() => _PulsingGlowState();
}

class _PulsingGlowState extends State<_PulsingGlow>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) => DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32),
        boxShadow: [
          BoxShadow(
            color: AppColors.rose.withValues(alpha: 0.15 + 0.25 * _c.value),
            blurRadius: 20 + 20 * _c.value,
            spreadRadius: 2 * _c.value,
          ),
        ],
      ),
      child: child,
    ),
    child: widget.child,
  );
}

/// The wallet balance as a pill in the home header.

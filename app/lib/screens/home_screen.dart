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
import 'language_screen.dart';
import 'profile_screen.dart';
import 'friends_screen.dart';
import 'wallet_screen.dart';
import 'stats_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.compact = false});

  /// Inside the phone layout's bottom bar: the header drops the buttons
  /// that the bar already has.
  final bool compact;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _want = 'any';
  bool _nearby = false;
  late List<String> _langs;

  static const _nearbyKm = 50.0;

  @override
  void initState() {
    super.initState();
    _langs = List.of(context.read<Session>().me!.languages);
    context.read<Session>().shareLocation();
    context.read<WalletService>().refresh().catchError((_) {});
    context.read<FriendsService>().refresh().catchError((_) {});
    final calls = context.read<CallService>();
    _updates = Updater.watch(() => mounted && !calls.busy && !_opening);
  }

  Timer? _updates;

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

  void _open(Widget page) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final me = context.watch<Session>().me!;
    final text = Theme.of(context).textTheme;
    // Keep the selection valid if the profile's languages changed.
    _langs.removeWhere((l) => !me.languages.contains(l));
    if (_langs.isEmpty) _langs = List.of(me.languages);

    return Scaffold(
      body: AuroraBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                  children: [
                    _header(i18n, me, text),
                    const SizedBox(height: 16),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: OnlineBadge(),
                    ),
                    const SizedBox(height: 16),
                    _hero(i18n, text),
                    const SizedBox(height: 22),
                    GlassCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SectionLabel(i18n.t('talk_to')),
                          Row(
                            children: [
                              for (final (w, icon, grad) in [
                                (
                                  'female',
                                  Icons.face_3_rounded,
                                  AppColors.brand,
                                ),
                                (
                                  'male',
                                  Icons.face_6_rounded,
                                  const LinearGradient(
                                    colors: [
                                      AppColors.violet,
                                      Color(0xFF40C4FF),
                                    ],
                                  ),
                                ),
                                (
                                  'any',
                                  Icons.diversity_3_rounded,
                                  AppColors.warm,
                                ),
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
                    ),
                    const SizedBox(height: 28),
                    _PulsingGlow(
                      child: GradientButton(
                        label: i18n.t('find_someone'),
                        icon: Icons.call_rounded,
                        height: 64,
                        onPressed: _find,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(I18n i18n, Me me, TextTheme text) => Row(
    children: [
      // Tapping your photo or name opens your profile.
      Expanded(
        child: Tooltip(
          message: i18n.t('my_profile'),
          child: InkWell(
            borderRadius: BorderRadius.circular(32),
            onTap: () => _open(const ProfileScreen(popOnDone: true)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  GradientAvatar(
                    name: me.displayName,
                    size: 48,
                    ring: false,
                    imageUrl: me.avatarUrl,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.t('app_name'),
                          style: text.bodySmall?.copyWith(
                            color: AppColors.muted,
                          ),
                        ),
                        Text(
                          me.displayName,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      // On phones Friends and Wallet live in the bottom bar (HomeShell),
      // which leaves the header room for the name.
      if (!widget.compact) ...[
        _CircleIcon(
          icon: Icons.people_alt_rounded,
          tooltip: i18n.t('friends_title'),
          badge: context.watch<FriendsService>().badge,
          onTap: () => _open(const FriendsScreen()),
        ),
        const SizedBox(width: 8),
      ],
      // Wallet balance, always in view; tap for the wallet.
      _BalancePill(onTap: () => _open(const WalletScreen())),
      const SizedBox(width: 8),
      PopupMenuButton<String>(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        onSelected: (v) {
          switch (v) {
            case 'profile':
              _open(const ProfileScreen(popOnDone: true));
            case 'stats':
              _open(const StatsScreen());
            case 'language':
              _open(const LanguageScreen(popOnDone: true));
            case 'logout':
              context.read<Session>().logout();
          }
        },
        itemBuilder: (_) => [
          _menu('profile', Icons.person_rounded, i18n.t('my_profile')),
          _menu('stats', Icons.insights_rounded, i18n.t('stats_title')),
          _menu('language', Icons.translate_rounded, i18n.t('choose_language')),
          _menu('logout', Icons.logout_rounded, i18n.t('logout')),
        ],
        child: const _CircleIcon(icon: Icons.more_horiz_rounded),
      ),
    ],
  );

  PopupMenuItem<String> _menu(String v, IconData icon, String label) =>
      PopupMenuItem(
        value: v,
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.violet),
            const SizedBox(width: 12),
            Text(label),
          ],
        ),
      );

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

class _CircleIcon extends StatelessWidget {
  const _CircleIcon({
    required this.icon,
    this.onTap,
    this.tooltip,
    this.badge = 0,
  });
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final c = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.85),
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: AppColors.violet.withValues(alpha: 0.1),
            blurRadius: 12,
          ),
        ],
      ),
      child: Icon(icon, color: AppColors.ink),
    );
    final Widget w = badge <= 0
        ? c
        : Stack(
            clipBehavior: Clip.none,
            children: [
              c,
              Positioned(
                right: -2,
                top: -2,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    gradient: AppColors.brand,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white, width: 1.5),
                  ),
                  child: Text(
                    badge > 99 ? '99+' : '$badge',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          );
    if (onTap == null) return w;
    return Tooltip(
      message: tooltip ?? '',
      child: GestureDetector(onTap: onTap, child: w),
    );
  }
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
class _BalancePill extends StatelessWidget {
  const _BalancePill({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final wallet = context.watch<WalletService>();
    if (!wallet.loaded || !wallet.enabled) return const SizedBox.shrink();
    return Tooltip(
      message: context.read<I18n>().t('wallet_title'),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: Ink(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(22),
              boxShadow: [
                BoxShadow(
                  color: AppColors.violet.withValues(alpha: 0.1),
                  blurRadius: 12,
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.account_balance_wallet_rounded,
                  size: 20,
                  color: Color(0xFFE0A100),
                ),
                const SizedBox(width: 6),
                Text(
                  wallet.format(wallet.balance),
                  style: const TextStyle(
                    color: AppColors.ink,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/rooms.dart';
import '../theme.dart';
import '../services/wallet.dart';
import '../widgets/fancy.dart';
import '../widgets/festive.dart';
import '../widgets/top_bar.dart';
import 'friends_screen.dart';
import 'home_screen.dart';
import 'profile_screen.dart';
import 'room_screen.dart';
import 'rooms_screen.dart';
import 'wallet_screen.dart';

/// The signed-in app: Home, Friends, Wallet and Profile under one top bar
/// that stays in the same place on every page. Wide screens switch pages
/// from the top bar; phones also get a bottom bar.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  /// Below this width the bottom bar is used.
  static const breakpoint = 600.0;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  AppTab _tab = AppTab.home;
  final _visited = <AppTab>{AppTab.home}; // built the first time they're opened

  void _go(AppTab t) => setState(() {
    _tab = t;
    _visited.add(t);
  });

  late final RoomsService _rooms = context.read<RoomsService>();

  StreamSubscription? _approvals, _notices;

  @override
  void initState() {
    super.initState();
    _rooms.addListener(_roomLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _roomLink());
    _approvals = _rooms.approvals.listen(_approved);
    _notices = _rooms.notices.listen((n) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.read<I18n>().t(n.key, n.args))),
      );
    });
  }

  @override
  void dispose() {
    _rooms.removeListener(_roomLink);
    _approvals?.cancel();
    _notices?.cancel();
    super.dispose();
  }

  /// Let into the room I asked to join: join it (with the fee I agreed to)
  /// and open it.
  Future<void> _approved(({String id, int fee}) w) async {
    if (!mounted) return;
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final wallet = context.read<WalletService>();
    messenger.showSnackBar(
      SnackBar(content: Text(i18n.t('room_approved_joining'))),
    );
    try {
      final paid = await _rooms.join(w.id, w.fee);
      if (paid != null) wallet.refresh().catchError((_) {});
      if (_rooms.current?.id == w.id) {
        nav.push(MaterialPageRoute(builder: (_) => const RoomScreen()));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  /// Opened with a room link (…/r/ROOM_ID): to Rooms, and into that room.
  Future<void> _roomLink() async {
    if (!mounted || _rooms.pendingLink == null) return;
    final id = _rooms.takeLink()!;
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    _go(AppTab.rooms);
    try {
      final room = await _rooms.fetch(id);
      if (!mounted) return;
      if (!room.live) {
        messenger.showSnackBar(SnackBar(content: Text(i18n.t('room_ended'))));
        return;
      }
      await openRoom(context, room);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  Widget _page(AppTab t) => switch (t) {
    AppTab.home => const HomeScreen(),
    AppTab.rooms => const RoomsScreen(),
    AppTab.friends => const FriendsScreen(),
    // Phones: a header with a back arrow to Home (desktop has the top bar).
    AppTab.wallet => WalletScreen(
      embedded: true,
      onBack: MediaQuery.sizeOf(context).width >= HomeShell.breakpoint
          ? null
          : () => _go(AppTab.home),
    ),
    AppTab.profile => const ProfileScreen(tab: true),
  };

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= HomeShell.breakpoint;
    // The phone's back button on another tab goes Home, not out of the app.
    return PopScope(
      canPop: _tab == AppTab.home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _go(AppTab.home);
      },
      child: Scaffold(
        body: FestiveLayer(
          child: AuroraBackground(
            child: SafeArea(
              bottom: wide,
              child: Column(
                children: [
                  // On phones only Home has the top bar; the other tabs use
                  // the whole screen (the bottom bar switches between them).
                  if (wide || _tab == AppTab.home)
                    TopBar(tab: _tab, onTab: _go, wide: wide),
                  if (_tab == AppTab.home) const Frame(child: FestiveBanner()),
                  Expanded(
                    child: IndexedStack(
                      index: _tab.index,
                      children: [
                        for (final t in AppTab.values)
                          _visited.contains(t)
                              ? _page(t)
                              : const SizedBox.shrink(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: wide ? null : _BottomBar(tab: _tab, onTab: _go),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.tab, required this.onTab});
  final AppTab tab;
  final ValueChanged<AppTab> onTab;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final badge = context.watch<FriendsService>().badge;
    Widget friends(bool selected) => Badge(
      isLabelVisible: badge > 0,
      label: Text(badge > 99 ? '99+' : '$badge'),
      backgroundColor: AppColors.rose,
      child: Icon(
        selected
            ? Icons.chat_bubble_rounded
            : Icons.chat_bubble_outline_rounded,
        color: selected ? AppColors.rose : null,
      ),
    );
    // Wallet isn't in the bar (the balance pill in the top bar opens it);
    // while it's open no bar item looks selected.
    const items = [AppTab.home, AppTab.rooms, AppTab.friends, AppTab.profile];
    final i = items.indexOf(tab);
    final none = i < 0;
    return NavigationBar(
      selectedIndex: none ? 0 : i,
      height: 68,
      backgroundColor: Colors.white,
      indicatorColor: none
          ? Colors.transparent
          : AppColors.rose.withValues(alpha: 0.14),
      onDestinationSelected: (i) => onTab(items[i]),
      destinations: [
        NavigationDestination(
          icon: const Icon(Icons.home_outlined),
          selectedIcon: none
              ? const Icon(Icons.home_outlined)
              : const Icon(Icons.home_rounded, color: AppColors.rose),
          label: i18n.t('nav_home'),
        ),
        NavigationDestination(
          icon: const Icon(Icons.podcasts_outlined),
          selectedIcon: const Icon(
            Icons.podcasts_rounded,
            color: AppColors.rose,
          ),
          label: i18n.t('nav_rooms'),
        ),
        NavigationDestination(
          icon: friends(false),
          selectedIcon: friends(true),
          label: i18n.t('nav_chats'),
        ),
        NavigationDestination(
          icon: const Icon(Icons.person_outline_rounded),
          selectedIcon: const Icon(Icons.person_rounded, color: AppColors.rose),
          label: i18n.t('nav_profile'),
        ),
      ],
    );
  }
}

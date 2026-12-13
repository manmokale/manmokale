import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/top_bar.dart';
import 'friends_screen.dart';
import 'home_screen.dart';
import 'language_screen.dart';
import 'people_screen.dart';
import 'profile_screen.dart';
import 'stats_screen.dart';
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

  void _menu(String v) {
    switch (v) {
      case 'profile':
        _go(AppTab.profile);
      case 'stats':
        _push(const StatsScreen());
      case 'language':
        _push(const LanguageScreen(popOnDone: true));
      case 'logout':
        context.read<Session>().logout();
    }
  }

  void _push(Widget page) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => page));

  Widget _page(AppTab t) => switch (t) {
    AppTab.home => const HomeScreen(),
    AppTab.people => const PeopleScreen(),
    AppTab.friends => const FriendsScreen(),
    AppTab.wallet => const WalletScreen(embedded: true),
    AppTab.profile => const ProfileScreen(tab: true),
  };

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= HomeShell.breakpoint;
    return Scaffold(
      body: AuroraBackground(
        child: SafeArea(
          bottom: wide,
          child: Column(
            children: [
              TopBar(tab: _tab, onTab: _go, wide: wide, onMenu: _menu),
              Expanded(
                child: IndexedStack(
                  index: _tab.index,
                  children: [
                    for (final t in AppTab.values)
                      _visited.contains(t) ? _page(t) : const SizedBox.shrink(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: wide ? null : _BottomBar(tab: _tab, onTab: _go),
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
        selected ? Icons.people_alt_rounded : Icons.people_alt_outlined,
        color: selected ? AppColors.rose : null,
      ),
    );
    // Wallet isn't in the bar (the balance pill in the top bar opens it);
    // while it's open no bar item looks selected.
    const items = [AppTab.home, AppTab.people, AppTab.friends, AppTab.profile];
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
          icon: const Icon(Icons.travel_explore_outlined),
          selectedIcon: const Icon(
            Icons.travel_explore_rounded,
            color: AppColors.rose,
          ),
          label: i18n.t('people'),
        ),
        NavigationDestination(
          icon: friends(false),
          selectedIcon: friends(true),
          label: i18n.t('friends_title'),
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

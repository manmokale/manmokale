import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../theme.dart';
import 'friends_screen.dart';
import 'home_screen.dart';
import 'profile_screen.dart';
import 'wallet_screen.dart';

/// The signed-in app. On phones: Home, Friends, Wallet and Profile in a
/// bottom bar, so the home header has room for the name. On wide screens
/// (browser, tablet) the home header keeps those buttons and there is no bar.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  /// Below this width the bottom bar is used.
  static const breakpoint = 600.0;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  final _visited = <int>{0}; // tabs are built the first time they're opened

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= HomeShell.breakpoint;
    if (wide) return const HomeScreen();

    final i18n = context.watch<I18n>();
    final badge = context.watch<FriendsService>().badge;
    final pages = <Widget>[
      const HomeScreen(compact: true),
      const FriendsScreen(),
      const WalletScreen(),
      const ProfileScreen(tab: true),
    ];
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          for (var i = 0; i < pages.length; i++)
            _visited.contains(i) ? pages[i] : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        height: 68,
        backgroundColor: Colors.white,
        indicatorColor: AppColors.rose.withValues(alpha: 0.14),
        onDestinationSelected: (i) => setState(() {
          _tab = i;
          _visited.add(i);
        }),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home_rounded, color: AppColors.rose),
            label: i18n.t('nav_home'),
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: badge > 0,
              label: Text(badge > 99 ? '99+' : '$badge'),
              backgroundColor: AppColors.rose,
              child: const Icon(Icons.people_alt_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: badge > 0,
              label: Text(badge > 99 ? '99+' : '$badge'),
              backgroundColor: AppColors.rose,
              child: const Icon(
                Icons.people_alt_rounded,
                color: AppColors.rose,
              ),
            ),
            label: i18n.t('friends_title'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.account_balance_wallet_outlined),
            selectedIcon: const Icon(
              Icons.account_balance_wallet_rounded,
              color: AppColors.rose,
            ),
            label: i18n.t('wallet_title'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.person_outline_rounded),
            selectedIcon: const Icon(
              Icons.person_rounded,
              color: AppColors.rose,
            ),
            label: i18n.t('nav_profile'),
          ),
        ],
      ),
    );
  }
}

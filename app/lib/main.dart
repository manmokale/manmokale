import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'screens/terms_screen.dart';
import 'screens/home_shell.dart';
import 'screens/language_screen.dart';
import 'screens/login_screen.dart';
import 'screens/profile_screen.dart';
import 'config.dart';
import 'services/api.dart';
import 'services/call_service.dart';
import 'services/friends.dart';
import 'services/handoff/handoff_stub.dart'
    if (dart.library.js_interop) 'services/handoff/handoff_web.dart';
import 'services/festive.dart';
import 'services/topics.dart';
import 'services/i18n.dart';
import 'services/presence.dart';
import 'services/rooms.dart';
import 'services/realtime.dart';
import 'services/session.dart';
import 'services/sounds.dart';
import 'services/wallet.dart';
import 'theme.dart';
import 'widgets/call_overlay.dart';
import 'widgets/fancy.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = Api();
  final i18n = I18n(api);
  final session = Session(api);
  final realtime = Realtime();
  await Future.wait([i18n.init(), session.init(), Sounds.init()]);
  // Not awaited: the app opens in its normal look and turns festive on reply.
  Festive.load(api);
  Topics.load(api);

  runApp(
    MultiProvider(
      providers: [
        Provider.value(value: realtime),
        ChangeNotifierProvider.value(value: i18n),
        ChangeNotifierProvider.value(value: session),
        ChangeNotifierProvider(
          create: (_) => Presence(api, realtime),
          lazy: false,
        ),
        // Not lazy: it must be listening before the socket connects, or early
        // server messages (like call.resumed) are lost.
        ChangeNotifierProvider(
          create: (_) => CallService(realtime),
          lazy: false,
        ),
        ChangeNotifierProvider(
          create: (_) => WalletService(api, realtime)
            ..coinLabel = (n, c) =>
                c == 1 ? i18n.t('coin_one') : i18n.t('coin_amount', {'n': n}),
          lazy: false,
        ),
        ChangeNotifierProvider(
          create: (_) => FriendsService(api, realtime),
          lazy: false,
        ),
        // Not lazy: room events must be heard as soon as the socket connects.
        ChangeNotifierProvider(
          create: (_) => RoomsService(api, realtime),
          lazy: false,
        ),
      ],
      child: const PreetooApp(),
    ),
  );
}

class PreetooApp extends StatelessWidget {
  const PreetooApp({super.key});

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    return MaterialApp(
      title: i18n.t('app_name'),
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      navigatorKey: CallUi.navigatorKey,
      home: const RootGate(),
      builder: (context, child) => ValueListenableBuilder<bool>(
        valueListenable: context.read<Realtime>().replaced,
        builder: (context, replaced, _) => Stack(
          children: [
            CallOverlay(child: child!),
            if (replaced) const Positioned.fill(child: _OpenElsewhere()),
          ],
        ),
      ),
    );
  }
}

/// Picks the first screen from app state: language -> login -> profile -> home.
class RootGate extends StatelessWidget {
  const RootGate({super.key});

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final session = context.watch<Session>();
    final rt = context.read<Realtime>();

    if (session.loading) {
      return const Scaffold(
        body: AuroraBackground(child: Center(child: BrandLockup())),
      );
    }
    if (i18n.lang == null) return const LanguageScreen();
    if (!session.loggedIn) {
      rt.disconnect();
      return const LoginScreen();
    }
    // Signing in for the admin app: send the sign-in back to it.
    if (adminHandoffPending()) {
      adminHandoff(AppConfig.adminUrl, session.api.token!);
      return const Scaffold(
        body: AuroraBackground(child: Center(child: BrandLockup())),
      );
    }
    if (!session.me!.termsAccepted) return const TermsGate();
    if (!session.me!.profileComplete) return const ProfileScreen();
    rt.connect(session.api.token!);
    return const HomeShell();
  }
}

/// Shown when the same account was opened in another tab or device.
class _OpenElsewhere extends StatelessWidget {
  const _OpenElsewhere();

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return Material(
      child: AuroraBackground(
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: GlassCard(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.devices_rounded, size: 48),
                      const SizedBox(height: 16),
                      Text(
                        i18n.t('session_replaced'),
                        textAlign: TextAlign.center,
                        style: text.titleMedium,
                      ),
                      const SizedBox(height: 24),
                      GradientButton(
                        label: i18n.t('use_here'),
                        icon: Icons.login_rounded,
                        onPressed: () => context.read<Realtime>().takeOver(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'screens/home_screen.dart';
import 'screens/language_screen.dart';
import 'screens/login_screen.dart';
import 'screens/profile_screen.dart';
import 'services/api.dart';
import 'services/call_service.dart';
import 'services/i18n.dart';
import 'services/presence.dart';
import 'services/realtime.dart';
import 'services/session.dart';
import 'theme.dart';
import 'widgets/fancy.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = Api();
  final i18n = I18n(api);
  final session = Session(api);
  final realtime = Realtime();
  await Future.wait([i18n.init(), session.init()]);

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
      ],
      child: const ManmokaleApp(),
    ),
  );
}

class ManmokaleApp extends StatelessWidget {
  const ManmokaleApp({super.key});

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    return MaterialApp(
      title: i18n.t('app_name'),
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const RootGate(),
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
        body: AuroraBackground(
          child: Center(child: Breathing(child: BrandMark(size: 96))),
        ),
      );
    }
    if (i18n.lang == null) return const LanguageScreen();
    if (!session.loggedIn) {
      rt.disconnect();
      return const LoginScreen();
    }
    if (!session.me!.profileComplete) return const ProfileScreen();
    rt.connect(session.api.token!);
    return const HomeScreen();
  }
}

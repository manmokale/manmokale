import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:web/web.dart' as web;

import 'api.dart';
import 'pages/dashboard.dart';
import 'pages/payouts.dart';
import 'pages/reports.dart';
import 'pages/rooms.dart';
import 'pages/settings.dart';
import 'pages/users.dart';
import 'ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = Api();
  await api.load(handedOff: _takeHandedOffToken());
  runApp(AdminApp(api: api));
}

/// preetoo.com/admin-signin sends admins back as /#token=...: take it and
/// remove it from the address bar and history at once.
String? _takeHandedOffToken() {
  final frag = Uri.base.fragment;
  if (!frag.startsWith('token=')) return null;
  web.window.history.replaceState(null, '', '/');
  return Uri.decodeComponent(frag.substring('token='.length));
}

class AdminApp extends StatelessWidget {
  const AdminApp({super.key, required this.api});
  final Api api;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Preetoo admin',
    debugShowCheckedModeBanner: false,
    theme: adminTheme(),
    home: Gate(api: api),
  );
}

/// Checks that the signed-in Preetoo account is an admin.
class Gate extends StatefulWidget {
  const Gate({super.key, required this.api});
  final Api api;

  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  String? _name; // signed in as this admin
  bool _checking = true;
  String _problem = '';

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _problem = '';
    });
    if (widget.api.token == null) {
      setState(() => _checking = false);
      return;
    }
    try {
      final me = await widget.api.get('/v1/admin/me');
      setState(() {
        _name = (me['display_name'] as String?) ?? '';
        _checking = false;
      });
    } on ApiException catch (e) {
      setState(() {
        _name = null;
        _checking = false;
        _problem = e.status == 404
            ? 'This account isn’t an admin.'
            : 'Sign-in failed: $e';
      });
    } catch (e) {
      setState(() {
        _checking = false;
        _problem = 'Couldn’t reach the server: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_name != null) {
      return Shell(
        api: widget.api,
        name: _name!,
        onSignOut: () async {
          await widget.api.signOut();
          setState(() => _name = null);
        },
      );
    }
    return SignIn(api: widget.api, problem: _problem, onRetry: _check);
  }
}

/// Not signed in as an admin: sign in to Preetoo on this site, or paste a
/// token (local development).
class SignIn extends StatefulWidget {
  const SignIn({
    super.key,
    required this.api,
    required this.problem,
    required this.onRetry,
  });
  final Api api;
  final String problem;
  final VoidCallback onRetry;

  @override
  State<SignIn> createState() => _SignInState();
}

class _SignInState extends State<SignIn> {
  final _token = TextEditingController();
  bool _showToken = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Preetoo admin',
                    style: text.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Sign in with your Preetoo admin account. You’ll come straight back here.',
                    style: text.bodyMedium?.copyWith(color: C.muted),
                  ),
                  if (widget.problem.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(widget.problem, style: const TextStyle(color: C.red)),
                  ],
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: () => launchUrl(
                      Uri.parse('$mainSite/admin-signin'),
                      webOnlyWindowName: '_self',
                    ),
                    icon: const Icon(Icons.login_rounded),
                    label: const Text('Sign in with Preetoo'),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () => setState(() => _showToken = !_showToken),
                    child: const Text('Use a token instead'),
                  ),
                  if (_showToken) ...[
                    TextField(
                      controller: _token,
                      decoration: const InputDecoration(
                        labelText: 'Sign-in token',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      obscureText: true,
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      onPressed: () async {
                        if (_token.text.trim().isEmpty) return;
                        await widget.api.useToken(_token.text);
                        widget.onRetry();
                      },
                      child: const Text('Continue'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The admin's pages: a side rail on wide screens, a bottom bar on phones.
class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.api,
    required this.name,
    required this.onSignOut,
  });
  final Api api;
  final String name;
  final VoidCallback onSignOut;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _i = 0;

  static const _items = [
    (Icons.dashboard_rounded, 'Dashboard'),
    (Icons.people_rounded, 'Users'),
    (Icons.flag_rounded, 'Reports'),
    (Icons.payments_rounded, 'Payouts'),
    (Icons.podcasts_rounded, 'Rooms'),
    (Icons.tune_rounded, 'Settings'),
  ];

  Widget _page() => switch (_i) {
    0 => DashboardPage(api: widget.api, go: (i) => setState(() => _i = i)),
    1 => UsersPage(api: widget.api),
    2 => ReportsPage(api: widget.api),
    3 => PayoutsPage(api: widget.api),
    4 => RoomsPage(api: widget.api),
    _ => SettingsPage(api: widget.api),
  };

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final page = KeyedSubtree(key: ValueKey(_i), child: _page());
    if (!wide) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Preetoo admin'),
          actions: [
            IconButton(
              tooltip: 'Sign out',
              onPressed: widget.onSignOut,
              icon: const Icon(Icons.logout_rounded),
            ),
          ],
        ),
        body: page,
        bottomNavigationBar: NavigationBar(
          selectedIndex: _i,
          onDestinationSelected: (i) => setState(() => _i = i),
          destinations: [
            for (final (icon, label) in _items)
              NavigationDestination(icon: Icon(icon), label: label),
          ],
        ),
      );
    }
    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: _i,
            onDestinationSelected: (i) => setState(() => _i = i),
            labelType: NavigationRailLabelType.all,
            backgroundColor: Colors.white,
            leading: Padding(
              padding: const EdgeInsets.fromLTRB(8, 16, 8, 24),
              child: Column(
                children: [
                  const Icon(Icons.favorite_rounded, color: C.rose, size: 32),
                  const SizedBox(height: 4),
                  const Text(
                    'Admin',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.name,
                    style: const TextStyle(color: C.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            trailing: Expanded(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: IconButton(
                    tooltip: 'Sign out',
                    onPressed: widget.onSignOut,
                    icon: const Icon(Icons.logout_rounded),
                  ),
                ),
              ),
            ),
            destinations: [
              for (final (icon, label) in _items)
                NavigationRailDestination(icon: Icon(icon), label: Text(label)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: page),
        ],
      ),
    );
  }
}

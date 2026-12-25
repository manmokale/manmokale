import 'package:web/web.dart' as web;

/// The admin app (admin.preetoo.com) sends admins to /admin-signin here;
/// once signed in, they go back with the sign-in.
bool adminHandoffPending() => web.window.location.pathname == '/admin-signin';

/// Goes to the admin app with the token in the URL fragment, which never
/// reaches a server; the admin app removes it from the address at once.
/// replace(): the hand-off page stays out of the back history.
void adminHandoff(String url, String token) =>
    web.window.location.replace('$url/#token=${Uri.encodeComponent(token)}');

import 'package:material_ui/material_ui.dart';

/// Brand colors, shared with the Preetoo app.
class C {
  static const rose = Color(0xFFFF5F8F);
  static const violet = Color(0xFF7C4DFF);
  static const ink = Color(0xFF1E1A33);
  static const muted = Color(0xFF6E6889);
  static const paper = Color(0xFFFAF7FC);
  static const green = Color(0xFF12A579);
  static const amber = Color(0xFFE09B00);
  static const red = Color(0xFFD93A4A);
}

ThemeData adminTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(
    seedColor: C.violet,
    primary: C.violet,
    secondary: C.rose,
    surface: Colors.white,
  ),
  scaffoldBackgroundColor: C.paper,
  cardTheme: CardThemeData(
    elevation: 0,
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: C.violet.withValues(alpha: 0.1)),
    ),
  ),
  snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  dialogTheme: const DialogThemeData(
    constraints: BoxConstraints(minWidth: 320, maxWidth: 460),
  ),
);

/// Paise as rupees: ₹1,234.50 (no paise when whole).
String rupees(num paise) {
  final r = paise / 100;
  final whole = r.truncate();
  final s = whole.abs().toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{2})+(\d)(?!\d))'),
    (m) => '${m[1]},',
  );
  final frac = (r - whole).abs();
  final tail = frac == 0 ? '' : frac.toStringAsFixed(2).substring(1);
  return '${r < 0 ? '-' : ''}₹$s$tail';
}

String when(String? iso) {
  final t = DateTime.tryParse(iso ?? '')?.toLocal();
  if (t == null) return '';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  if (d.inDays < 30) return '${d.inDays} d ago';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)}';
}

/// A small colored label, such as a status.
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.color = C.muted});
  final String text;
  final Color color;

  static Color forStatus(String s) => switch (s) {
    'active' || 'paid' || 'actioned' => C.green,
    'suspended' || 'processing' || 'reviewed' || 'requested' => C.amber,
    'banned' || 'failed' || 'open' => C.red,
    _ => C.muted,
  };

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      text,
      style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 12),
    ),
  );
}

/// Loads [load] and shows a spinner, an error with Retry, or [build].
class Loader<T> extends StatefulWidget {
  const Loader({super.key, required this.load, required this.build});
  final Future<T> Function() load;
  final Widget Function(BuildContext, T, VoidCallback reload) build;

  @override
  State<Loader<T>> createState() => LoaderState<T>();
}

class LoaderState<T> extends State<Loader<T>> {
  T? _data;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  void didUpdateWidget(Loader<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.load != widget.load) reload();
  }

  Future<void> reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await widget.load();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_data == null && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_data == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Couldn’t load: $_error'),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: reload, child: const Text('Retry')),
          ],
        ),
      );
    }
    return widget.build(context, _data as T, reload);
  }
}

/// A page's title row with an optional trailing widget.
class PageHeader extends StatelessWidget {
  const PageHeader(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: Theme.of(context).textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

class Empty extends StatelessWidget {
  const Empty(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(48),
    child: Center(
      child: Text(text, style: const TextStyle(color: C.muted)),
    ),
  );
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String message, {
  String action = 'Confirm',
  bool danger = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(backgroundColor: C.red)
                : null,
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

/// Asks for one line of text (a transfer reference, a reason).
Future<String?> askText(
  BuildContext context,
  String title,
  String label, {
  String action = 'Save',
  bool required = true,
}) {
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onChanged: (_) => set(() {}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: required && ctrl.text.trim().isEmpty
                ? null
                : () => Navigator.pop(c, ctrl.text.trim()),
            child: Text(action),
          ),
        ],
      ),
    ),
  );
}

void toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// Runs an admin action, telling the admin how it went.
Future<bool> run(
  BuildContext context,
  Future<void> Function() action,
  String done,
) async {
  try {
    await action();
    if (context.mounted) toast(context, done);
    return true;
  } catch (e) {
    if (context.mounted) toast(context, 'Failed: $e');
    return false;
  }
}

class Avatar extends StatelessWidget {
  const Avatar(this.name, this.url, {super.key, this.size = 40});
  final String name;
  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: size / 2,
    backgroundColor: C.violet.withValues(alpha: 0.15),
    foregroundImage: (url ?? '').isEmpty ? null : NetworkImage(url!),
    child: Text(
      name.isEmpty ? '?' : name.characters.first.toUpperCase(),
      style: const TextStyle(color: C.violet, fontWeight: FontWeight.w700),
    ),
  );
}

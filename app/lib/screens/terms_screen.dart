import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/api.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/shimmer.dart';
import '../widgets/top_bar.dart';

/// The terms and conditions, as the server has them (text and version).
class TermsDoc {
  TermsDoc(this.json);
  final Map<String, dynamic> json;
  int get version => (json['version'] as num?)?.toInt() ?? 0;
  String get updated => json['updated'] ?? '';
  String get title => json['title'] ?? '';
  String get intro => json['intro'] ?? '';
  List<(String, String)> get sections => [
    for (final s in json['sections'] ?? const [])
      (s['heading'] as String? ?? '', s['body'] as String? ?? ''),
  ];

  /// In the app's language (the server falls back to its default one).
  static Future<TermsDoc> fetch(Api api, String? lang) async => TermsDoc(
    Map<String, dynamic>.from(
      await api.get('/v1/terms?lang=${Uri.encodeQueryComponent(lang ?? 'en')}'),
    ),
  );
}

/// Shows the terms. With [onAccept], an "I agree" button at the bottom calls
/// it with the version read; without, they are only to read (Profile).
class TermsScreen extends StatefulWidget {
  const TermsScreen({
    super.key,
    this.terms,
    this.onAccept,
    this.notice,
    this.onLogout,
  });

  /// Already loaded (the login screen has them); otherwise fetched here.
  final TermsDoc? terms;
  final Future<void> Function(TermsDoc terms)? onAccept;

  /// A line above the terms, e.g. "We've updated our terms".
  final String? notice;

  /// The way out when someone won't accept (after login: log out).
  final VoidCallback? onLogout;

  @override
  State<TermsScreen> createState() => _TermsScreenState();
}

class _TermsScreenState extends State<TermsScreen> {
  TermsDoc? _terms;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _terms = widget.terms;
    if (_terms == null) _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final t = await TermsDoc.fetch(
        context.read<Session>().api,
        context.read<I18n>().lang,
      );
      if (mounted) setState(() => _terms = t);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _accept() async {
    final t = _terms;
    if (t == null || widget.onAccept == null) return;
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await widget.onAccept!(t);
    } on ApiException catch (e) {
      // They changed while being read: show the new ones.
      if (e.code == 'terms_outdated') {
        if (mounted) setState(() => _terms = null);
        await _load();
      } else {
        messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    final t = _terms;

    Widget body;
    if (t != null) {
      body = ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          if (widget.notice != null) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.violet.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                widget.notice!,
                style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (t.updated.isNotEmpty)
            Text(
              i18n.t('terms_updated', {'date': t.updated}),
              style: text.bodySmall?.copyWith(color: AppColors.muted),
            ),
          const SizedBox(height: 12),
          Text(t.intro, style: text.bodyMedium?.copyWith(height: 1.5)),
          for (final (heading, para) in t.sections) ...[
            const SizedBox(height: 22),
            Text(
              heading,
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(para, style: text.bodyMedium?.copyWith(height: 1.5)),
          ],
        ],
      );
    } else if (_error != null) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(i18n.error(_error!)),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(i18n.t('try_again')),
            ),
          ],
        ),
      );
    } else {
      body = const SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 32),
        child: Shimmer(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Bone(width: 140, height: 12),
              SizedBox(height: 16),
              Bone(height: 12),
              SizedBox(height: 8),
              Bone(height: 12),
              SizedBox(height: 8),
              FractionallySizedBox(widthFactor: 0.6, child: Bone(height: 12)),
              SizedBox(height: 28),
              Bone(width: 200, height: 18),
              SizedBox(height: 12),
              Bone(height: 12),
              SizedBox(height: 8),
              Bone(height: 12),
              SizedBox(height: 8),
              FractionallySizedBox(widthFactor: 0.7, child: Bone(height: 12)),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: widget.onLogout == null,
        title: Text(
          t?.title.isNotEmpty == true ? t!.title : i18n.t('terms_link'),
        ),
      ),
      body: Frame(maxWidth: 720, child: body),
      bottomNavigationBar: widget.onAccept == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Align(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        GradientButton(
                          label: i18n.t('i_agree'),
                          icon: Icons.check_rounded,
                          loading: _busy,
                          onPressed: t == null ? null : _accept,
                        ),
                        if (widget.onLogout != null)
                          TextButton(
                            onPressed: _busy ? null : widget.onLogout,
                            child: Text(i18n.t('logout')),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// After login, when I haven't accepted the current terms (they changed, or
/// the account is older than them): read and accept, or log out.
class TermsGate extends StatelessWidget {
  const TermsGate({super.key});

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final session = context.read<Session>();
    return TermsScreen(
      notice: session.me!.termsVersion > 0 ? i18n.t('terms_changed') : null,
      onAccept: (t) => session.acceptTerms(t.version),
      onLogout: session.logout,
    );
  }
}

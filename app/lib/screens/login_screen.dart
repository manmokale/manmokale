import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../services/api.dart';
import '../services/google_auth.dart';
import '../services/i18n.dart';
import '../services/presence.dart';
import '../services/session.dart';
import 'language_screen.dart';
import 'terms_screen.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/online_badge.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _phone = TextEditingController();
  final _otp = TextEditingController();
  String? _sentTo;
  bool _busy = false;
  Timer? _presenceTimer;
  StreamSubscription<String>? _google;
  bool _googleReady = false; // the web button renders only after init

  // The terms must be accepted before logging in; the login sends the
  // version accepted, and the server records it.
  TermsDoc? _terms;
  bool _agreed = false;

  Future<void> _loadTerms() async {
    try {
      final t = await TermsDoc.fetch(
        context.read<Session>().api,
        context.read<I18n>().lang,
      );
      if (mounted) setState(() => _terms = t);
    } catch (_) {
      // Login still works: the terms are then asked for right after it.
    }
  }

  void _needAgree() {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.read<I18n>().t('terms_need_agree'))),
    );
  }

  Future<void> _openTerms() => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (ctx) => TermsScreen(
        terms: _terms,
        onAccept: (t) async {
          setState(() {
            _terms = t;
            _agreed = true;
          });
          Navigator.of(ctx).pop();
        },
      ),
    ),
  );

  Widget _termsRow(I18n i18n, TextTheme text) => InkWell(
    borderRadius: BorderRadius.circular(12),
    onTap: () => setState(() => _agreed = !_agreed),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Checkbox(
            value: _agreed,
            onChanged: (v) => setState(() => _agreed = v ?? false),
          ),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: text.bodyMedium,
                children: [
                  TextSpan(text: '${i18n.t('terms_agree_prefix')} '),
                  WidgetSpan(
                    alignment: PlaceholderAlignment.baseline,
                    baseline: TextBaseline.alphabetic,
                    child: GestureDetector(
                      onTap: _openTerms,
                      child: Text(
                        i18n.t('terms_link'),
                        style: text.bodyMedium?.copyWith(
                          color: AppColors.violet,
                          fontWeight: FontWeight.w700,
                          decoration: TextDecoration.underline,
                          decorationColor: AppColors.violet,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );

  @override
  void initState() {
    super.initState();
    if (GoogleAuth.supported) {
      // Completed Google sign-ins (the web button reports here too) log in.
      GoogleAuth.init()
          .then((_) {
            if (!mounted) return;
            _google = GoogleAuth.idTokens.listen(
              (t) {
                // Google's own web button can't be disabled: check here.
                if (!_agreed) return _needAgree();
                _run(
                  () => context.read<Session>().googleLogin(
                    t,
                    terms: _terms?.version,
                  ),
                );
              },
              onError: (_) {}, // closed or failed sheet: stay on this screen
            );
            setState(() => _googleReady = true);
          })
          .catchError((_) {});
    }
    _loadTerms();
    // No socket before login: poll the public count instead.
    final presence = context.read<Presence>();
    presence.refresh();
    _presenceTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => presence.refresh(),
    );
  }

  @override
  void dispose() {
    _presenceTimer?.cancel();
    _google?.cancel();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() fn) async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await fn();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _send() => _run(() async {
    final phone = _phone.text.trim();
    try {
      final devCode = await context.read<Session>().requestOtp(phone);
      if (devCode != null) _otp.text = devCode; // dev servers only
    } on ApiException catch (e) {
      // Sent again within the server's cooldown (back, then Send): the
      // earlier OTP is still valid, so go on to enter it.
      if (e.code != 'otp_cooldown' || !mounted) rethrow;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.read<I18n>().t('otp_already_sent'))),
      );
    }
    setState(() => _sentTo = phone);
  });

  void _verify() => _run(
    () => context.read<Session>().verifyOtp(
      _sentTo!,
      _otp.text.trim(),
      terms: _terms?.version,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const LanguageScreen(popOnDone: true),
              ),
            ),
            icon: const Icon(Icons.translate_rounded, size: 20),
            label: Text(i18n.languageName(i18n.lang ?? 'en')),
            style: TextButton.styleFrom(foregroundColor: AppColors.violet),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: AuroraBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  const SizedBox(height: 40),
                  const Center(child: Breathing(child: BrandMark(size: 96))),
                  const SizedBox(height: 22),
                  ShaderMask(
                    shaderCallback: (r) => AppColors.brand.createShader(r),
                    child: Text(
                      i18n.t('app_name'),
                      textAlign: TextAlign.center,
                      style: text.displaySmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    i18n.t('home_title'),
                    textAlign: TextAlign.center,
                    style: text.titleMedium?.copyWith(color: AppColors.muted),
                  ),
                  const SizedBox(height: 14),
                  const Center(child: OnlineBadge(showTalking: false)),
                  const SizedBox(height: 36),
                  GlassCard(
                    padding: const EdgeInsets.all(22),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 300),
                      transitionBuilder: (child, a) => FadeTransition(
                        opacity: a,
                        child: SlideTransition(
                          position: Tween(
                            begin: const Offset(0.1, 0),
                            end: Offset.zero,
                          ).animate(a),
                          child: child,
                        ),
                      ),
                      child: _sentTo == null
                          ? Column(
                              key: const ValueKey('start'),
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _termsRow(i18n, text),
                                const SizedBox(height: 12),
                                if (GoogleAuth.supported &&
                                    (_googleReady || !GoogleAuth.usesWebButton))
                                  _googleStep(i18n, text, divider: _phoneLogin),
                                if (_phoneLogin) _phoneStep(i18n, text),
                              ],
                            )
                          : _otpStep(i18n, text),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.lock_outline_rounded,
                        size: 16,
                        color: AppColors.muted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '18+',
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Production builds sign in with Google only, where it works (Android has
  // no Google sign-in yet, so phone stays there).
  static bool get _phoneLogin => AppConfig.phoneLogin || !GoogleAuth.supported;

  Widget _phoneStep(I18n i18n, TextTheme text) => Column(
    key: const ValueKey('phone'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        i18n.t('phone_title'),
        style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _phone,
        keyboardType: TextInputType.phone,
        style: text.titleMedium,
        // A 10-digit Indian mobile number (the +91 is shown in front).
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(10),
        ],
        decoration: InputDecoration(
          hintText: i18n.t('phone_hint'),
          prefixIcon: const Padding(
            padding: EdgeInsets.only(left: 16, right: 8),
            child: Text(
              '🇮🇳  +91',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 0,
            minHeight: 0,
          ),
        ),
        onSubmitted: (_) {
          if (_phone.text.length == 10) _send();
        },
      ),
      const SizedBox(height: 18),
      // Disabled until all 10 digits are in.
      ValueListenableBuilder(
        valueListenable: _phone,
        builder: (_, v, _) => GradientButton(
          label: i18n.t('send_otp'),
          icon: Icons.sms_rounded,
          loading: _busy,
          onPressed: v.text.length == 10 && _agreed ? _send : null,
        ),
      ),
    ],
  );

  /// "Continue with Google" above the phone form, with an "or" divider.
  Widget _googleStep(I18n i18n, TextTheme text, {required bool divider}) {
    final line = Expanded(
      child: Divider(color: AppColors.muted.withValues(alpha: 0.25)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _agreed ? 1 : 0.45,
          child: GoogleButton(
            label: i18n.t('continue_with_google'),
            loading: _busy,
            onPressed: _agreed ? () => _run(GoogleAuth.signIn) : _needAgree,
          ),
        ),
        if (divider) ...[
          const SizedBox(height: 18),
          Row(
            children: [
              line,
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  i18n.t('or_phone'),
                  style: text.bodySmall?.copyWith(color: AppColors.muted),
                ),
              ),
              line,
            ],
          ),
          const SizedBox(height: 18),
        ],
      ],
    );
  }

  Widget _otpStep(I18n i18n, TextTheme text) => Column(
    key: const ValueKey('otp'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        i18n.t('otp_title', {'phone': _sentTo!}),
        style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _otp,
        keyboardType: TextInputType.number,
        maxLength: 6,
        textAlign: TextAlign.center,
        style: text.headlineSmall?.copyWith(
          letterSpacing: 14,
          fontWeight: FontWeight.w700,
        ),
        decoration: InputDecoration(
          hintText: '••••••',
          counterText: '',
          helperText: i18n.t('otp_hint'),
        ),
        onSubmitted: (_) => _verify(),
      ),
      const SizedBox(height: 18),
      GradientButton(
        label: i18n.t('verify'),
        icon: Icons.verified_rounded,
        loading: _busy,
        onPressed: _verify,
      ),
      const SizedBox(height: 6),
      TextButton(
        onPressed: _busy ? null : () => setState(() => _sentTo = null),
        child: Text(i18n.t('cancel')),
      ),
    ],
  );
}

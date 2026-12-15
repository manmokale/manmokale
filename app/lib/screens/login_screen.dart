import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../services/google_auth.dart';
import '../services/i18n.dart';
import '../services/presence.dart';
import '../services/session.dart';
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

  @override
  void initState() {
    super.initState();
    if (GoogleAuth.supported) {
      // Completed Google sign-ins (the web button reports here too) log in.
      GoogleAuth.init()
          .then((_) {
            if (!mounted) return;
            _google = GoogleAuth.idTokens.listen(
              (t) => _run(() => context.read<Session>().googleLogin(t)),
              onError: (_) {}, // closed or failed sheet: stay on this screen
            );
            setState(() => _googleReady = true);
          })
          .catchError((_) {});
    }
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
    final devCode = await context.read<Session>().requestOtp(phone);
    if (devCode != null) _otp.text = devCode; // dev servers only
    setState(() => _sentTo = phone);
  });

  void _verify() =>
      _run(() => context.read<Session>().verifyOtp(_sentTo!, _otp.text.trim()));

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return Scaffold(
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
          onPressed: v.text.length == 10 ? _send : null,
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
        GoogleButton(
          label: i18n.t('continue_with_google'),
          loading: _busy,
          onPressed: () => _run(GoogleAuth.signIn),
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

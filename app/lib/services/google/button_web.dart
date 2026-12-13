import 'package:google_sign_in_web/web_only.dart' as web;
import 'package:material_ui/material_ui.dart';

/// On web the button must be Google's own; signing in through it reports on
/// GoogleSignIn.instance.authenticationEvents. [onPressed] is unused.
const usesWebButton = true;

class GoogleButton extends StatelessWidget {
  const GoogleButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.loading = false,
  });
  final String label;
  final VoidCallback onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 44,
    child: loading
        ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
        : Center(
            child: web.renderButton(
              configuration: web.GSIButtonConfiguration(
                theme: web.GSIButtonTheme.outline,
                size: web.GSIButtonSize.large,
                text: web.GSIButtonText.continueWith,
                shape: web.GSIButtonShape.pill,
                minimumWidth: 300,
              ),
            ),
          ),
  );
}

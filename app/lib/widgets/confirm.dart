import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';

/// Asks before a step that can't be undone with one tap. True when confirmed.
/// [action] labels the confirming button; [keepKey] the one that backs out.
Future<bool> confirm(
  BuildContext context,
  String message, {
  required String action,
  String keepKey = 'keep',
}) async {
  final i18n = context.read<I18n>();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(i18n.t(keepKey)),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return ok == true;
}

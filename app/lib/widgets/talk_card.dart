import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import 'fancy.dart';

/// How I take paid calls: listed on People and my per-minute rate. ("Take
/// calls" is switched on Home; the intro is edited with the profile.)
class TalkCard extends StatefulWidget {
  const TalkCard({super.key});

  @override
  State<TalkCard> createState() => _TalkCardState();
}

class _TalkCardState extends State<TalkCard> {
  late bool _public;
  late int _rate;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _fromMe();
  }

  void _fromMe() {
    final me = context.read<Session>().me!;
    _public = me.publicProfile;
    _rate = me.ratePerMinute;
  }

  @override
  void dispose() {
    super.dispose();
  }

  /// Saves the switch or the rate as soon as it changes.
  Future<void> _save({bool? public, int? rate}) async {
    final i18n = context.read<I18n>();
    final session = context.read<Session>();
    final messenger = ScaffoldMessenger.of(context);
    final before = (_public, _rate);
    setState(() {
      _public = public ?? _public;
      _rate = rate ?? _rate;
      _saving = true;
    });
    try {
      await session.saveTalk(
        public: _public,
        rate: _rate,
        bio: session.me!.bio,
      );
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('talk_saved'))));
    } catch (e) {
      // Show what is really saved.
      if (mounted) {
        setState(() {
          _public = before.$1;
          _rate = before.$2;
        });
      }
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final text = Theme.of(context).textTheme;
    final keepPct = (10000 - wallet.talkCutBps) ~/ 100;
    final rates = [0, ...wallet.talkRates];
    if (!rates.contains(_rate)) rates.add(_rate);

    Widget toggle({
      required IconData icon,
      required String title,
      required String hint,
      required bool value,
      required ValueChanged<bool>? onChanged,
    }) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      secondary: Icon(icon, color: value ? AppColors.rose : AppColors.muted),
      title: Text(
        title,
        style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
      ),
      subtitle: Text(
        hint,
        style: text.bodySmall?.copyWith(color: AppColors.muted),
      ),
      value: value,
      onChanged: onChanged,
    );

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            i18n.t('talk_card'),
            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          toggle(
            icon: Icons.public_rounded,
            title: i18n.t('talk_public'),
            hint: i18n.t('talk_public_hint'),
            value: _public,
            onChanged: _saving ? null : (v) => _save(public: v),
          ),
          if (wallet.talkEnabled) ...[
            const SizedBox(height: 10),
            Text(
              i18n.t('talk_rate'),
              style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in rates)
                  ChoiceChip(
                    label: Text(
                      r == 0
                          ? i18n.t('free_call')
                          : i18n.t('per_min', {'amount': wallet.format(r)}),
                    ),
                    selected: _rate == r,
                    onSelected: _saving || _rate == r
                        ? null
                        : (_) => _save(rate: r),
                    selectedColor: AppColors.rose.withValues(alpha: 0.16),
                    shape: const StadiumBorder(),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              i18n.t('talk_rate_hint', {'pct': '$keepPct'}),
              style: text.bodySmall?.copyWith(color: AppColors.muted),
            ),
          ],
        ],
      ),
    );
  }
}

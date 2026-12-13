import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import 'fancy.dart';

/// How I take calls: available now, listed on People, my per-minute rate,
/// and a short intro people see.
class TalkCard extends StatefulWidget {
  const TalkCard({super.key});

  @override
  State<TalkCard> createState() => _TalkCardState();
}

class _TalkCardState extends State<TalkCard> {
  late bool _public;
  late int _rate;
  final _bio = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _fromMe();
    _bio.addListener(() => setState(() {}));
  }

  void _fromMe() {
    final me = context.read<Session>().me!;
    _public = me.publicProfile;
    _rate = me.ratePerMinute;
    _bio.text = me.bio;
  }

  @override
  void dispose() {
    _bio.dispose();
    super.dispose();
  }

  bool get _dirty {
    final me = context.read<Session>().me!;
    return _public != me.publicProfile ||
        _rate != me.ratePerMinute ||
        _bio.text.trim() != me.bio;
  }

  Future<void> _save() async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      await context.read<Session>().saveTalk(
        public: _public,
        rate: _rate,
        bio: _bio.text.trim(),
      );
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('talk_saved'))));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final fs = context.watch<FriendsService>();
    final text = Theme.of(context).textTheme;
    final keepPct = (10000 - wallet.talkCutBps) ~/ 100;
    final rates = [0, ...wallet.talkRates];
    if (!rates.contains(_rate)) rates.add(_rate);

    Widget toggle({
      required IconData icon,
      required String title,
      required String hint,
      required bool value,
      required ValueChanged<bool> onChanged,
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
            icon: Icons.phone_in_talk_rounded,
            title: i18n.t('talk_taking'),
            hint: i18n.t('friend_calls_hint'),
            value: fs.callsOpen,
            onChanged: (v) => fs.setCallsOpen(v).catchError((Object e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(i18n.error(e))));
              }
            }),
          ),
          toggle(
            icon: Icons.public_rounded,
            title: i18n.t('talk_public'),
            hint: i18n.t('talk_public_hint'),
            value: _public,
            onChanged: (v) => setState(() => _public = v),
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
                    onSelected: (_) => setState(() => _rate = r),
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
          const SizedBox(height: 16),
          TextField(
            controller: _bio,
            maxLength: 200,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              labelText: i18n.t('talk_bio'),
              hintText: i18n.t('talk_bio_hint'),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          if (_dirty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(
                  onPressed: _saving ? null : () => setState(_fromMe),
                  child: Text(i18n.t('cancel')),
                ),
                const Spacer(),
                FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.check_rounded),
                  label: Text(i18n.t('save')),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

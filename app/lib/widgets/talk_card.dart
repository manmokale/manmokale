import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import 'fancy.dart';

/// How I take paid calls: listed on People, my per-minute rate, and a short
/// intro people see. ("Take calls" itself is switched on Home.)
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

  void _resetBio() => _bio.text = context.read<Session>().me!.bio;

  @override
  void dispose() {
    _bio.dispose();
    super.dispose();
  }

  /// Only the intro needs Save; the switch and the rate save as they change.
  bool get _dirty => _bio.text.trim() != context.read<Session>().me!.bio;

  /// Saves at once. [bio] is the saved intro unless Save was pressed, so an
  /// intro still being typed isn't sent by flipping the switch.
  Future<void> _save({bool? public, int? rate, bool withBio = false}) async {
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
        bio: withBio ? _bio.text.trim() : session.me!.bio,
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
                  onPressed: _saving ? null : () => setState(_resetBio),
                  child: Text(i18n.t('cancel')),
                ),
                const Spacer(),
                FilledButton.icon(
                  onPressed: _saving ? null : () => _save(withBio: true),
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

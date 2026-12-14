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
  late bool _video;
  late int _videoRate;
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
    _video = me.videoCalls;
    _videoRate = me.videoRatePerMinute;
  }

  @override
  void dispose() {
    super.dispose();
  }

  /// Saves the switch or the rate as soon as it changes.
  Future<void> _save({
    bool? public,
    int? rate,
    bool? video,
    int? videoRate,
  }) async {
    final i18n = context.read<I18n>();
    final session = context.read<Session>();
    final messenger = ScaffoldMessenger.of(context);
    final before = (_public, _rate, _video, _videoRate);
    setState(() {
      _public = public ?? _public;
      _rate = rate ?? _rate;
      _video = video ?? _video;
      _videoRate = videoRate ?? _videoRate;
      _saving = true;
    });
    try {
      await session.saveTalk(
        public: _public,
        rate: _rate,
        bio: session.me!.bio,
        videoCalls: _video,
        videoRate: _videoRate,
      );
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('talk_saved'))));
    } catch (e) {
      // Show what is really saved.
      if (mounted) {
        setState(() {
          _public = before.$1;
          _rate = before.$2;
          _video = before.$3;
          _videoRate = before.$4;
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
    final videoRates = [0, ...wallet.videoRates];
    if (!videoRates.contains(_videoRate)) videoRates.add(_videoRate);

    String label(int r) => r == 0
        ? i18n.t('free_call')
        : i18n.t('per_min', {'amount': wallet.format(r)});

    // One kind of call: icon, name, current rate (or a switch), and the rates
    // to pick from in a single scrolling row.
    Widget panel({
      required IconData icon,
      required Color color,
      required String title,
      required String subtitle,
      Widget? trailing,
      List<int>? rates,
      int current = 0,
      void Function(int)? pick,
    }) => Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withValues(alpha: 0.14)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: text.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: text.bodySmall?.copyWith(color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          if (rates != null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in rates)
                  Builder(
                    builder: (_) {
                      final on = r == current;
                      return Material(
                        color: on ? color : Colors.white,
                        shape: StadiumBorder(
                          side: BorderSide(
                            color: on
                                ? color
                                : AppColors.muted.withValues(alpha: 0.25),
                          ),
                        ),
                        child: InkWell(
                          customBorder: const StadiumBorder(),
                          onTap: _saving || on ? null : () => pick!(r),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            child: Text(
                              // The header says "per minute"; chips show the amount.
                              r == 0 ? i18n.t('free_call') : wallet.format(r),
                              style: TextStyle(
                                color: on ? Colors.white : AppColors.ink,
                                fontWeight: on
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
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
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(
              Icons.public_rounded,
              color: _public ? AppColors.rose : AppColors.muted,
            ),
            title: Text(
              i18n.t('talk_public'),
              style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              i18n.t('talk_public_hint'),
              style: text.bodySmall?.copyWith(color: AppColors.muted),
            ),
            value: _public,
            onChanged: _saving ? null : (v) => _save(public: v),
          ),
          const SizedBox(height: 8),
          panel(
            icon: Icons.call_rounded,
            color: AppColors.rose,
            title: i18n.t('voice_calls'),
            subtitle: label(_rate),
            rates: wallet.talkEnabled ? rates : null,
            current: _rate,
            pick: (r) => _save(rate: r),
          ),
          const SizedBox(height: 10),
          panel(
            icon: Icons.videocam_rounded,
            color: AppColors.violet,
            title: i18n.t('video_calls'),
            subtitle: _video ? label(_videoRate) : i18n.t('video_calls_hint'),
            trailing: Switch(
              value: _video,
              onChanged: _saving ? null : (v) => _save(video: v),
            ),
            rates: _video && wallet.talkEnabled ? videoRates : null,
            current: _videoRate,
            pick: (r) => _save(videoRate: r),
          ),
          if (wallet.talkEnabled) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: AppColors.muted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    i18n.t('talk_rate_hint', {'pct': '$keepPct'}),
                    style: text.bodySmall?.copyWith(color: AppColors.muted),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

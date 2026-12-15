import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../screens/person_screen.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/paid_call.dart';
import 'shimmer.dart';

/// A public profile: anyone can call them, at their rate, while they take calls.
class PublicPerson {
  PublicPerson(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'];
  String get name => json['display_name'] ?? '';
  String get gender => json['gender'] ?? '';
  int get age => (json['age'] as num?)?.toInt() ?? 0;
  String? get avatarUrl => json['avatar_url'];
  List<String> get languages =>
      List<String>.from(json['languages'] ?? const []);
  String get bio => json['bio'] ?? '';
  int get rate => (json['rate_per_minute'] as num?)?.toInt() ?? 0;
  bool get videoCalls => json['video_calls'] == true;
  int get videoRate => (json['video_rate_per_minute'] as num?)?.toInt() ?? 0;
  bool get online => json['online'] == true;
  bool get available => json['available'] == true;
  bool get friend => json['friend'] == true;
  int get stories => (json['stories'] as num?)?.toInt() ?? 0;
  bool get unseenStories => json['unseen_stories'] == true;

  Peer get peer => Peer.full(
    id,
    name,
    gender,
    avatarUrl,
    rate: rate,
    videoCalls: videoCalls,
    videoRate: videoRate,
  );
}

/// People with a public profile, shown on Home under "Find someone": who's
/// taking calls, at what rate, and a button to call them. Hidden while
/// nobody is listed.
class PeopleSection extends StatefulWidget {
  const PeopleSection({super.key, this.wide = false});

  /// Desktop: a grid across the page; phones: one card per row.
  final bool wide;

  @override
  State<PeopleSection> createState() => PeopleSectionState();
}

class PeopleSectionState extends State<PeopleSection> {
  List<PublicPerson> _people = [];
  bool _loaded = false; // the first answer came (shimmer until then)
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    reload();
    // Who is online changes all the time.
    _poll = Timer.periodic(const Duration(seconds: 20), (_) => reload());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// Re-reads the list (also on Home's pull to refresh).
  Future<void> reload() async {
    try {
      final d = await context.read<Session>().api.get('/v1/people');
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _people = [
          for (final p in d['people'] ?? const [])
            PublicPerson(Map<String, dynamic>.from(p)),
        ];
      });
    } catch (_) {
      // Keep what we have; the next poll tries again.
      if (mounted && !_loaded) setState(() => _loaded = true);
    }
  }

  void _call(PublicPerson p, {bool video = false}) =>
      startDirectCall(context, p.peer, video: video);

  /// Opens their profile; back on Home, the list refreshes (story rings).
  Future<void> _open(PublicPerson p) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonScreen(userId: p.id, name: p.name),
      ),
    );
    reload();
  }

  @override
  Widget build(BuildContext context) {
    if (_loaded && _people.isEmpty) return const SizedBox.shrink();
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 36, 4, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.t('people_title'),
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                i18n.t('people_hint'),
                style: text.bodyMedium?.copyWith(color: AppColors.muted),
              ),
            ],
          ),
        ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: widget.wide ? 360 : 640,
            mainAxisExtent: 210,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
          ),
          itemCount: _loaded ? _people.length : 2,
          itemBuilder: (_, i) => !_loaded
              ? const _PersonCardBones()
              : _PersonCard(
                  person: _people[i],
                  onTap: () => _open(_people[i]),
                  onCall: () => _call(_people[i]),
                  onVideo: () => _call(_people[i], video: true),
                ),
        ),
      ],
    );
  }
}

/// A person card's shape while the list loads.
class _PersonCardBones extends StatelessWidget {
  const _PersonCardBones();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.78),
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
    ),
    child: const Shimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Bone.circle(56),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Bone(width: 120, height: 16),
                    SizedBox(height: 8),
                    Bone(width: 80, height: 12),
                  ],
                ),
              ),
              Bone(width: 64, height: 26, radius: 20),
            ],
          ),
          SizedBox(height: 16),
          Bone(height: 12),
          SizedBox(height: 8),
          FractionallySizedBox(widthFactor: 0.6, child: Bone(height: 12)),
          Spacer(),
          Bone(height: 40, radius: 20),
        ],
      ),
    ),
  );
}

class _PersonCard extends StatelessWidget {
  const _PersonCard({
    required this.person,
    required this.onTap,
    required this.onCall,
    required this.onVideo,
  });
  final PublicPerson person;
  final VoidCallback onTap, onCall, onVideo;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    context.watch<WalletService>(); // rate labels use its currency
    final text = Theme.of(context).textTheme;
    final p = person;
    return Material(
      color: Colors.white.withValues(alpha: 0.78),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.9)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _Avatar(person: p, size: 56),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.age > 0 ? '${p.name}, ${p.age}' : p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        _Status(person: p),
                      ],
                    ),
                  ),
                  _RateChip(rate: p.rate),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(
                child: Text(
                  p.bio.isNotEmpty
                      ? p.bio
                      : p.languages.map(i18n.languageName).join(' · '),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium?.copyWith(color: AppColors.ink),
                ),
              ),
              _CallButton(person: p, onCall: onCall, onVideo: onVideo),
            ],
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.person, required this.size});
  final PublicPerson person;
  final double size;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      GradientAvatar(name: person.name, size: size, imageUrl: person.avatarUrl),
      if (person.online)
        Positioned(
          right: size * 0.02,
          bottom: size * 0.02,
          child: Container(
            width: size * 0.24,
            height: size * 0.24,
            decoration: BoxDecoration(
              color: person.available ? AppColors.mint : AppColors.coral,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2.5),
            ),
          ),
        ),
    ],
  );
}

class _Status extends StatelessWidget {
  const _Status({required this.person});
  final PublicPerson person;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final (label, color) = person.available
        ? (i18n.t('people_available'), const Color(0xFF12A579))
        : person.online
        ? (i18n.t('people_online'), AppColors.coral)
        : (i18n.t('people_offline'), AppColors.muted);
    return Text(
      label,
      style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 13),
    );
  }
}

class _RateChip extends StatelessWidget {
  const _RateChip({required this.rate});
  final int rate;

  @override
  Widget build(BuildContext context) {
    final paid = rate > 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        gradient: paid ? AppColors.warm : null,
        color: paid ? null : AppColors.mint.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        rateLabel(context, rate),
        style: TextStyle(
          color: paid ? Colors.white : const Color(0xFF0E8A63),
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
    );
  }
}

class _CallButton extends StatelessWidget {
  const _CallButton({
    required this.person,
    required this.onCall,
    required this.onVideo,
  });
  final PublicPerson person;
  final VoidCallback onCall, onVideo;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final p = person;
    final label = p.rate > 0
        ? i18n.t('call_rate', {
            'amount': context.read<WalletService>().format(p.rate),
          })
        : i18n.t('call_free');
    if (!p.available) {
      return OutlinedButton.icon(
        onPressed: null,
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(40)),
        icon: const Icon(Icons.call_end_rounded, size: 18),
        label: Text(
          p.online
              ? i18n.t('call_unavailable', {'name': p.name})
              : i18n.t('people_offline'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    final voice = GradientButton(
      label: label,
      icon: Icons.call_rounded,
      height: 40,
      onPressed: onCall,
    );
    if (!p.videoCalls) return voice;
    // They take video calls too: a second button at their video rate.
    final wallet = context.read<WalletService>();
    return Row(
      children: [
        Expanded(child: voice),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: onVideo,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(40),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              foregroundColor: AppColors.violet,
              side: const BorderSide(color: AppColors.violet, width: 1.4),
            ),
            icon: const Icon(Icons.videocam_rounded, size: 18),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                p.videoRate > 0
                    ? i18n.t('video_short_rate', {
                        'amount': wallet.format(p.videoRate),
                      })
                    : i18n.t('video_short_free'),
                maxLines: 1,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

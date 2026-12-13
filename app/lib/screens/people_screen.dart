import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/paid_call.dart';
import '../widgets/top_bar.dart';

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
  bool get online => json['online'] == true;
  bool get available => json['available'] == true;
  bool get friend => json['friend'] == true;

  Peer get peer => Peer(id, name, gender, avatarUrl, rate);
}

/// People with a public profile: see who's taking calls and call them.
class PeopleScreen extends StatefulWidget {
  const PeopleScreen({super.key});

  @override
  State<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends State<PeopleScreen> {
  List<PublicPerson>? _people;
  Object? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    // Who is online changes all the time.
    _poll = Timer.periodic(const Duration(seconds: 20), (_) => _load());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await context.read<Session>().api.get('/v1/people');
      if (!mounted) return;
      setState(() {
        _people = [
          for (final p in d['people'] ?? const [])
            PublicPerson(Map<String, dynamic>.from(p)),
        ];
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _call(PublicPerson p) => startDirectCall(context, p.peer);

  void _open(PublicPerson p) => showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (_) => _ProfileSheet(
      person: p,
      onCall: () {
        Navigator.pop(context);
        _call(p);
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    final people = _people;

    Widget body;
    if (people == null) {
      body = _error == null
          ? const Center(child: CircularProgressIndicator())
          : Center(child: Text(i18n.error(_error!)));
    } else if (people.isEmpty) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.travel_explore_rounded,
              size: 56,
              color: AppColors.muted,
            ),
            const SizedBox(height: 12),
            Text(i18n.t('people_empty'), style: text.titleMedium),
          ],
        ),
      );
    } else {
      body = GridView.builder(
        padding: const EdgeInsets.only(bottom: 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 360,
          mainAxisExtent: 210,
          crossAxisSpacing: 14,
          mainAxisSpacing: 14,
        ),
        itemCount: people.length,
        itemBuilder: (_, i) => _PersonCard(
          person: people[i],
          onTap: () => _open(people[i]),
          onCall: () => _call(people[i]),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Frame(
        child: RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(i18n.t('people_title'), style: text.headlineSmall),
                      const SizedBox(height: 4),
                      Text(
                        i18n.t('people_hint'),
                        style: text.bodyMedium?.copyWith(
                          color: AppColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverFillRemaining(hasScrollBody: true, child: body),
            ],
          ),
        ),
      ),
    );
  }
}

class _PersonCard extends StatelessWidget {
  const _PersonCard({
    required this.person,
    required this.onTap,
    required this.onCall,
  });
  final PublicPerson person;
  final VoidCallback onTap, onCall;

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
              _CallButton(person: p, onCall: onCall),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProfileSheet extends StatelessWidget {
  const _ProfileSheet({required this.person, required this.onCall});
  final PublicPerson person;
  final VoidCallback onCall;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    final p = person;
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.fromLTRB(
        24,
        12,
        24,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.muted.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 20),
          _Avatar(person: p, size: 96),
          const SizedBox(height: 12),
          Text(
            p.age > 0 ? '${p.name}, ${p.age}' : p.name,
            style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          _Status(person: p, center: true),
          const SizedBox(height: 14),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: [
              _RateChip(rate: p.rate),
              for (final l in p.languages)
                Chip(
                  label: Text(i18n.languageName(l)),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          if (p.bio.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              p.bio,
              textAlign: TextAlign.center,
              style: text.bodyLarge?.copyWith(color: AppColors.ink),
            ),
          ],
          const SizedBox(height: 22),
          SizedBox(
            width: double.infinity,
            child: _CallButton(person: p, onCall: onCall, big: true),
          ),
        ],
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
  const _Status({required this.person, this.center = false});
  final PublicPerson person;
  final bool center;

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
      textAlign: center ? TextAlign.center : null,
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
    this.big = false,
  });
  final PublicPerson person;
  final VoidCallback onCall;
  final bool big;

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
        style: OutlinedButton.styleFrom(
          minimumSize: Size.fromHeight(big ? 52 : 40),
        ),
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
    return GradientButton(
      label: label,
      icon: Icons.call_rounded,
      height: big ? 52 : 40,
      onPressed: onCall,
    );
  }
}

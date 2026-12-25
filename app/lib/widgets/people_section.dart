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

  /// Their city's name, or '' when they haven't set one.
  String get city => (json['city'] as Map?)?['city'] as String? ?? '';
  List<String> get topics => List<String>.from(json['topics'] ?? const []);
  int get rate => (json['rate_per_minute'] as num?)?.toInt() ?? 0;
  bool get videoCalls => json['video_calls'] == true;
  int get videoRate => (json['video_rate_per_minute'] as num?)?.toInt() ?? 0;
  bool get online => json['online'] == true;
  bool get available => json['available'] == true;
  bool get friend => json['friend'] == true;
  int get stories => (json['stories'] as num?)?.toInt() ?? 0;
  bool get unseenStories => json['unseen_stories'] == true;
  DateTime? get joinedAt =>
      DateTime.tryParse(json['joined_at'] ?? '')?.toLocal();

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
  String? _next; // cursor of the page after the ones shown; null at the end
  bool _loadingMore = false;
  bool _reloading = false;
  // Bumped by every reload: a page that was loading across one is dropped.
  int _gen = 0;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    reload();
    // Who is online changes all the time.
    _poll = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!_reloading) reload();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// One page of People from [cursor] (null = the first), and the next
  /// page's cursor (null at the end).
  Future<(List<PublicPerson>, String?)> _page(String? cursor) async {
    final d = await context.read<Session>().api.get(
      cursor == null
          ? '/v1/people'
          : '/v1/people?cursor=${Uri.encodeQueryComponent(cursor)}',
    );
    return (
      [
        for (final p in d['people'] ?? const [])
          PublicPerson(Map<String, dynamic>.from(p)),
      ],
      d['next'] as String?,
    );
  }

  /// Adds [more] to [into], skipping anyone already there: presence can
  /// change between pages, moving someone onto the next one too.
  static void _merge(List<PublicPerson> into, List<PublicPerson> more) {
    final ids = {for (final p in into) p.id};
    into.addAll(more.where((p) => ids.add(p.id)));
  }

  /// Re-reads the list, as many pages as were showing, so scrolling down
  /// isn't undone. Polls and coming back from a profile keep the cards where
  /// they are and only update them (presence, story rings), adding anyone new
  /// at the end: re-sorting by presence would move cards under the reader.
  /// Pull to refresh ([reorder]) takes the server's order.
  Future<void> reload({bool reorder = false}) async {
    final gen = ++_gen;
    _reloading = true;
    try {
      final want = _people.length;
      final people = <PublicPerson>[];
      String? cursor;
      do {
        final (page, next) = await _page(cursor);
        _merge(people, page);
        cursor = next;
      } while (cursor != null && people.length < want);
      if (!mounted || gen != _gen) return; // a newer reload took over
      setState(() {
        _loaded = true;
        _people = reorder ? people : _keepOrder(_people, people);
        _next = cursor;
      });
    } catch (_) {
      // Keep what we have; the next poll tries again.
      if (mounted && !_loaded) setState(() => _loaded = true);
    } finally {
      if (gen == _gen) _reloading = false;
    }
  }

  /// [fresh] in the order of [shown]: those still listed keep their place
  /// with fresh details, newcomers go after them.
  static List<PublicPerson> _keepOrder(
    List<PublicPerson> shown,
    List<PublicPerson> fresh,
  ) {
    final byId = {for (final p in fresh) p.id: p};
    final out = [for (final p in shown) ?byId.remove(p.id)];
    return out..addAll(byId.values);
  }

  /// The next page, when Home scrolls near the end of the cards.
  Future<void> loadMore() async {
    final cursor = _next;
    // Not during a reload: it would replace the list with one counted
    // before this page landed, and the page would vanish under the reader.
    if (!_loaded || cursor == null || _loadingMore || _reloading) return;
    final gen = _gen;
    setState(() => _loadingMore = true);
    try {
      final (page, next) = await _page(cursor);
      if (!mounted || gen != _gen) return; // a reload came in between
      setState(() {
        _merge(_people, page);
        _next = next;
      });
    } catch (_) {
      // Try again on the next scroll.
    } finally {
      if (mounted) setState(() => _loadingMore = false);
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
        // Cards take their content's height (no bio, a shorter card); side
        // by side, a row's cards match its tallest.
        LayoutBuilder(
          builder: (context, box) {
            const gap = 14.0;
            final maxExtent = widget.wide ? 360.0 : 640.0;
            final cols = ((box.maxWidth + gap) / (maxExtent + gap)).ceil();
            final count = _loaded ? _people.length : 2;
            Widget card(int i) => !_loaded
                ? const _PersonCardBones()
                : _PersonCard(
                    person: _people[i],
                    onTap: () => _open(_people[i]),
                    onCall: () => _call(_people[i]),
                    onVideo: () => _call(_people[i], video: true),
                  );
            return Column(
              children: [
                for (var r = 0; r < count; r += cols) ...[
                  if (r > 0) const SizedBox(height: gap),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var c = 0; c < cols; c++) ...[
                          if (c > 0) const SizedBox(width: gap),
                          Expanded(
                            child: r + c < count
                                ? card(r + c)
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
        if (_loadingMore)
          const Padding(
            padding: EdgeInsets.only(top: 18),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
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
                    Bone(width: 110, height: 12),
                  ],
                ),
              ),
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
    context.watch<WalletService>(); // call button prices use its currency
    final text = Theme.of(context).textTheme;
    final p = person;
    // Frosted like the "I want to talk to" card above.
    return GlassCard(
      padding: EdgeInsets.zero,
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
                        // "Name, 24": a long name is cut, the age stays.
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                p.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (p.age > 0)
                              Text(
                                ', ${p.age}',
                                style: text.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                          ],
                        ),
                        // "Pune · Marathi · Hindi", the city in bold.
                        if (p.city.isNotEmpty || p.languages.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text.rich(
                            TextSpan(
                              children: [
                                if (p.city.isNotEmpty)
                                  TextSpan(
                                    text: p.city,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.ink,
                                    ),
                                  ),
                                if (p.city.isNotEmpty && p.languages.isNotEmpty)
                                  const TextSpan(text: ' · '),
                                TextSpan(
                                  text: p.languages
                                      .map(i18n.languageName)
                                      .join(' · '),
                                ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (p.bio.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  p.bio,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium?.copyWith(color: AppColors.ink),
                ),
              ],
              const SizedBox(height: 14),
              // Pins the buttons to the bottom when a row-mate is taller.
              const Spacer(),
              CallButtons.person(p, onCall: onCall, onVideo: onVideo),
            ],
          ),
        ),
      ),
    );
  }
}

/// The dot on someone's photo: green free to call, coral busy, grey offline.
Color presenceColor({required bool available, required bool online}) =>
    available
    ? AppColors.mint
    : online
    ? AppColors.coral
    : const Color(0xFFB8B2C2);

class _Avatar extends StatelessWidget {
  const _Avatar({required this.person, required this.size});
  final PublicPerson person;
  final double size;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      GradientAvatar(name: person.name, size: size, imageUrl: person.avatarUrl),
      Positioned(
        right: size * 0.02,
        bottom: size * 0.02,
        child: Container(
          width: size * 0.24,
          height: size * 0.24,
          decoration: BoxDecoration(
            color: presenceColor(
              available: person.available,
              online: person.online,
            ),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
          ),
        ),
      ),
    ],
  );
}

/// The voice (and, if they take them, video) call buttons with just the price,
/// as on the public cards and someone's profile. When they can't be called now
/// the same buttons show faded, and a tap says why.
class CallButtons extends StatelessWidget {
  const CallButtons({
    super.key,
    required this.name,
    required this.rate,
    required this.videoRate,
    required this.videoCalls,
    required this.available,
    required this.online,
    required this.onCall,
    required this.onVideo,
    this.height = 40,
  });

  CallButtons.person(
    PublicPerson p, {
    super.key,
    required this.onCall,
    required this.onVideo,
    this.height = 40,
  }) : name = p.name,
       rate = p.rate,
       videoRate = p.videoRate,
       videoCalls = p.videoCalls,
       available = p.available,
       online = p.online;

  final String name;
  final int rate, videoRate;
  final bool videoCalls, available, online;
  final VoidCallback onCall, onVideo;
  final double height;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    // Just the price: the phone and camera icons say which call it is.
    String price(int rate) => rateLabel(context, rate);
    void why() => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          online
              ? i18n.t('call_unavailable', {'name': name})
              : i18n.t('people_offline'),
        ),
      ),
    );
    final can = available;
    // Voice is the plain button; video, the richer call, gets the gradient.
    final voice = OutlinedButton.icon(
      onPressed: can ? onCall : why,
      style: OutlinedButton.styleFrom(
        minimumSize: Size.fromHeight(height),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        foregroundColor: AppColors.violet,
        side: const BorderSide(color: AppColors.violet, width: 1.4),
      ),
      icon: const Icon(Icons.call_rounded, size: 18),
      label: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          price(rate),
          maxLines: 1,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
    );
    // They take video calls too: a second button at their video rate.
    final Widget buttons = !videoCalls
        ? voice
        : Row(
            children: [
              Expanded(child: voice),
              const SizedBox(width: 8),
              Expanded(
                child: GradientButton(
                  label: price(videoRate),
                  icon: Icons.videocam_rounded,
                  height: height,
                  compact: true,
                  onPressed: can ? onVideo : why,
                ),
              ),
            ],
          );
    return can ? buttons : Opacity(opacity: 0.4, child: buttons);
  }
}

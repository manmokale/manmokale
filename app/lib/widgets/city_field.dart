import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/places.dart';
import '../services/session.dart';
import '../theme.dart';
import 'fancy.dart';

/// Country, then state, then city. [onChanged] gets the city once all three
/// are picked, and null while a choice above it changed and it isn't yet.
class CityField extends StatefulWidget {
  const CityField({super.key, required this.value, required this.onChanged});
  final Place? value;
  final ValueChanged<Place?> onChanged;

  @override
  State<CityField> createState() => _CityFieldState();
}

class _CityFieldState extends State<CityField> {
  // What's picked so far (the city's code is its id).
  PlaceOption? _country, _state, _city;

  @override
  void initState() {
    super.initState();
    _from(widget.value);
  }

  @override
  void didUpdateWidget(CityField old) {
    super.didUpdateWidget(old);
    if (widget.value != null && widget.value!.id != old.value?.id) {
      _from(widget.value);
    }
  }

  void _from(Place? p) {
    if (p == null) {
      // Most people are in India: start there.
      _country ??= const PlaceOption('IN', 'India');
      return;
    }
    _country = PlaceOption(p.countryCode, p.country);
    _state = PlaceOption(p.stateCode, p.state);
    _city = PlaceOption('${p.id}', p.city);
  }

  PlacesApi get _api => PlacesApi(context.read<Session>().api);

  void _emit() {
    final c = _country, s = _state, city = _city;
    widget.onChanged(
      c == null || s == null || city == null
          ? null
          : Place(
              id: int.parse(city.code),
              city: city.name,
              stateCode: s.code,
              state: s.name,
              countryCode: c.code,
              country: c.name,
            ),
    );
  }

  Future<void> _pick(String which) async {
    final i18n = context.read<I18n>();
    final api = _api;
    final Future<PlaceOption?> picking = switch (which) {
      'country' => _PickSheet.show(
        context,
        title: i18n.t('pick_country'),
        load: (_) => api.countries(),
        filterLocally: true,
      ),
      'state' => _PickSheet.show(
        context,
        title: i18n.t('pick_state'),
        load: (_) => api.states(_country!.code),
        filterLocally: true,
      ),
      _ => _PickSheet.show(
        context,
        title: i18n.t('pick_city'),
        load: (q) => api.cities(_country!.code, _state!.code, q),
      ),
    };
    final got = await picking;
    if (got == null || !mounted) return;
    setState(() {
      switch (which) {
        case 'country':
          if (got.code != _country?.code) _state = _city = null;
          _country = got;
        case 'state':
          if (got.code != _state?.code) _city = null;
          _state = got;
        default:
          _city = got;
      }
    });
    _emit();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    Widget tile(
      String which,
      IconData icon,
      PlaceOption? v,
      bool enabled,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white.withValues(alpha: enabled ? 0.85 : 0.5),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: enabled ? () => _pick(which) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Icon(icon, color: AppColors.muted),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.t(which),
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(color: AppColors.muted),
                      ),
                      Text(
                        v?.name ?? i18n.t('pick_$which'),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: v == null
                              ? FontWeight.w400
                              : FontWeight.w600,
                          color: v == null ? AppColors.muted : null,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.expand_more_rounded, color: AppColors.muted),
              ],
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel(i18n.t('city_title')),
        tile('country', Icons.public_rounded, _country, true),
        tile('state', Icons.map_rounded, _state, _country != null),
        tile(
          'city',
          Icons.location_city_rounded,
          _city,
          _country != null && _state != null,
        ),
      ],
    );
  }
}

/// A searchable list in a bottom sheet. With [filterLocally] the list loads
/// once and the search filters it; otherwise each search asks [load] again.
class _PickSheet extends StatefulWidget {
  const _PickSheet({
    required this.title,
    required this.load,
    required this.filterLocally,
  });
  final String title;
  final Future<List<PlaceOption>> Function(String q) load;
  final bool filterLocally;

  static Future<PlaceOption?> show(
    BuildContext context, {
    required String title,
    required Future<List<PlaceOption>> Function(String q) load,
    bool filterLocally = false,
  }) => showModalBottomSheet<PlaceOption>(
    context: context,
    isScrollControlled: true,
    builder: (_) =>
        _PickSheet(title: title, load: load, filterLocally: filterLocally),
  );

  @override
  State<_PickSheet> createState() => _PickSheetState();
}

class _PickSheetState extends State<_PickSheet> {
  List<PlaceOption> _all = [];
  bool _loading = true;
  bool _failed = false;
  String _q = '';
  Timer? _debounce;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _fetch() async {
    final ask = ++_asked;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final list = await widget.load(widget.filterLocally ? '' : _q);
      if (!mounted || ask != _asked) return;
      setState(() {
        _all = list;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || ask != _asked) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _search(String v) {
    _q = v.trim();
    if (widget.filterLocally) {
      setState(() {});
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _fetch);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    final q = _q.toLowerCase();
    final shown = widget.filterLocally && q.isNotEmpty
        ? _all.where((o) => o.name.toLowerCase().contains(q)).toList()
        : _all;
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.75,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            0,
            20,
            MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.title,
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              TextField(
                autofocus: true,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: i18n.t('search_places'),
                ),
                onChanged: _search,
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading && shown.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : _failed
                    ? Center(
                        child: TextButton(
                          onPressed: _fetch,
                          child: Text(i18n.t('try_again')),
                        ),
                      )
                    : shown.isEmpty
                    ? Center(
                        child: Text(
                          i18n.t('no_places'),
                          style: text.bodyMedium?.copyWith(
                            color: AppColors.muted,
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: shown.length,
                        itemBuilder: (context, i) => ListTile(
                          title: Text(shown[i].name),
                          onTap: () => Navigator.pop(context, shown[i]),
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  i18n.t('places_credit'),
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(color: AppColors.muted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

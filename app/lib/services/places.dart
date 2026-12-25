import 'api.dart';

/// A city with its state and country, as a profile holds it.
class Place {
  const Place({
    required this.id,
    required this.city,
    required this.stateCode,
    required this.state,
    required this.countryCode,
    required this.country,
  });

  final int id;
  final String city;
  final String stateCode;
  final String state;
  final String countryCode;
  final String country;

  static Place? fromJson(Object? j) {
    if (j is! Map) return null;
    return Place(
      id: (j['id'] as num?)?.toInt() ?? 0,
      city: j['city'] as String? ?? '',
      stateCode: j['state_code'] as String? ?? '',
      state: j['state'] as String? ?? '',
      countryCode: j['country_code'] as String? ?? '',
      country: j['country'] as String? ?? '',
    );
  }

  /// "Pune, Maharashtra" (the country too when it isn't India).
  String get label => [
    city,
    if (state.isNotEmpty) state,
    if (countryCode != 'IN' && country.isNotEmpty) country,
  ].join(', ');
}

/// A code and a name: a country, a state, or a city (its id as the code).
class PlaceOption {
  const PlaceOption(this.code, this.name);
  final String code;
  final String name;
}

/// The country, state and city lists (GET /v1/places/...). Countries and
/// states are kept once loaded.
class PlacesApi {
  PlacesApi(this.api);
  final Api api;

  static List<PlaceOption>? _countries;
  static final _states = <String, List<PlaceOption>>{};

  Future<List<PlaceOption>> countries() async => _countries ??= [
    for (final c in (await api.get('/v1/places/countries'))['countries'] ?? [])
      PlaceOption(c['code'], c['name']),
  ];

  Future<List<PlaceOption>> states(
    String country,
  ) async => _states[country] ??= [
    for (final s
        in (await api.get(
              '/v1/places/states?country=${Uri.encodeQueryComponent(country)}',
            ))['states'] ??
            [])
      PlaceOption(s['code'], s['name']),
  ];

  /// The biggest cities in a state matching q (at most 50).
  Future<List<PlaceOption>> cities(
    String country,
    String state,
    String q,
  ) async {
    final query = Uri(
      queryParameters: {'country': country, 'state': state, 'q': q},
    ).query;
    return [
      for (final c
          in (await api.get('/v1/places/cities?$query'))['cities'] ?? [])
        PlaceOption('${c['id']}', c['name']),
    ];
  }

  /// The city nearest the location I shared, if any.
  Future<Place?> guess() async =>
      Place.fromJson((await api.get('/v1/me/city-guess'))['city']);
}

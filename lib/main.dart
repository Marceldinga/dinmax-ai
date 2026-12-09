import 'dart:async';
import 'dart:math';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  runApp(const SkyIntelligenceApp());
}

const String _apiBaseUrl = String.fromEnvironment('API_BASE_URL');

Uri _apiUri(String path, [Map<String, String>? query]) {
  final base = _apiBaseUrl.isEmpty ? Uri.base : Uri.parse(_apiBaseUrl);
  return base.resolve(path).replace(queryParameters: query);
}

class TimeZoneChoice {
  final String id;

  const TimeZoneChoice(this.id);

  String get label =>
      '${id.split('/').last.replaceAll('_', ' ')} · ${id.replaceAll('_', ' ')}';
}

class WorldCity {
  final String name;
  final String? region;
  final String? country;
  final String timezone;
  final double? latitude;
  final double? longitude;
  final String? _displayName;

  const WorldCity({
    required this.name,
    required this.timezone,
    this.region,
    this.country,
    this.latitude,
    this.longitude,
    String? displayName,
  }) : _displayName = displayName;

  factory WorldCity.fromJson(Map<String, dynamic> json) => WorldCity(
    name: json['name'] as String? ?? '',
    region: json['admin1'] as String?,
    country: json['country'] as String?,
    timezone: json['timezone'] as String,
    latitude: (json['latitude'] as num?)?.toDouble(),
    longitude: (json['longitude'] as num?)?.toDouble(),
  );

  factory WorldCity.fromTimeZone(TimeZoneChoice choice) => WorldCity(
    name: choice.id.split('/').last.replaceAll('_', ' '),
    timezone: choice.id,
    displayName: choice.label,
  );

  String get label {
    if (_displayName != null) return _displayName;
    return [
      name,
      region,
      country,
    ].whereType<String>().where((part) => part.isNotEmpty).join(', ');
  }
}

final List<TimeZoneChoice> timeZoneChoices = _loadTimeZoneChoices();

List<TimeZoneChoice> _loadTimeZoneChoices() {
  tzdata.initializeTimeZones();
  final choices = tz.timeZoneDatabase.locations.keys
      .where((id) => !id.startsWith('Etc/') && !id.startsWith('SystemV/'))
      .map(TimeZoneChoice.new)
      .toList();
  choices.sort((a, b) => a.label.compareTo(b.label));
  return choices;
}

class WorldClock extends StatefulWidget {
  final String? timeZoneId;
  final String? locationLabel;

  const WorldClock({super.key, required this.timeZoneId, this.locationLabel});

  @override
  State<WorldClock> createState() => _WorldClockState();
}

class _WorldClockState extends State<WorldClock> {
  late final Stream<DateTime> _ticks;

  @override
  void initState() {
    super.initState();
    _ticks = Stream<DateTime>.periodic(
      const Duration(seconds: 1),
      (_) => DateTime.now(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DateTime>(
      stream: _ticks,
      initialData: DateTime.now(),
      builder: (context, snapshot) {
        final now = _timeForZone(widget.timeZoneId);
        final time =
            '${_twoDigits(now.hour)}:${_twoDigits(now.minute)}:${_twoDigits(now.second)}';
        final date =
            '${_weekday(now.weekday)}, ${_month(now.month)} ${now.day}';
        final timeZoneId = widget.timeZoneId;
        final zoneLabel = timeZoneId == null
            ? 'Device local time'
            : widget.locationLabel ?? TimeZoneChoice(timeZoneId).label;
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: const Color(0xFF101827),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFF26364D)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.max,
            children: [
              const Icon(Icons.schedule, color: Color(0xFF64D8FF), size: 17),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$zoneLabel  ·  $time  ·  $date',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFD8E1ED),
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static DateTime _timeForZone(String? id) {
    if (id == null) return DateTime.now();
    return tz.TZDateTime.from(DateTime.now().toUtc(), tz.getLocation(id));
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  static String _weekday(int weekday) =>
      const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][weekday - 1];

  static String _month(int month) => const [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ][month - 1];
}

class SkyIntelligenceApp extends StatelessWidget {
  const SkyIntelligenceApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Sky Intelligence',
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF070B14),
        fontFamily: 'sans-serif',
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF64D8FF),
          secondary: Color(0xFF8B5CF6),
          surface: Color(0xFF101827),
        ),
      ),
      home: const DashboardPage(),
    );
  }
}

class Satellite {
  final String name;
  final int norad;
  final double latitude;
  final double longitude;
  final double altitude;
  final double speed;
  final String category;
  final String orbitClass;
  final double? periodMinutes;
  final Color color;

  const Satellite({
    required this.name,
    required this.norad,
    required this.latitude,
    required this.longitude,
    required this.altitude,
    required this.speed,
    required this.category,
    this.orbitClass = 'Unknown',
    this.periodMinutes,
    required this.color,
  });
}

bool satelliteNameMatchesQuestion(String satelliteName, String question) {
  final normalizedQuestion = question.toLowerCase();
  final genericTerms = {'sat', 'satellite', 'satellites', 'space', 'object'};
  final nameTerms = RegExp(r'[a-z0-9]+')
      .allMatches(satelliteName.toLowerCase())
      .map((match) => match.group(0)!)
      .where((term) => term.length >= 3 && !genericTerms.contains(term));
  return nameTerms.any(
    (term) => RegExp('\\b${RegExp.escape(term)}\\b').hasMatch(normalizedQuestion),
  );
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage>
    with SingleTickerProviderStateMixin {
  int activePage = 0;
  int selectedIndex = 0;
  String altitudeFilter = 'All';
  String satelliteQuery = '';
  String? selectedTimeZoneId;
  String? selectedTimeZoneLabel;
  TextEditingController? weatherAutocompleteController;
  int citySearchGeneration = 0;
  String? placeSearchError;
  late final AnimationController globeRotation;
  late final Timer dashboardRefreshTimer;
  final TextEditingController monitorLatitudeController =
      TextEditingController(text: '38.9072');
  final TextEditingController monitorLongitudeController =
      TextEditingController(text: '-77.0369');
  double monitorLatitude = 38.9072;
  double monitorLongitude = -77.0369;
  bool loadingIntelligence = false;
  String? intelligenceError;
  Map<String, dynamic>? intelligenceData;
  double dragRotation = 0;
  bool chatResponding = false;
  final TextEditingController chatController = TextEditingController();
  final List<Map<String, String>> messages = [
    {
      'role': 'assistant',
      'text':
          'Hello! Ask about satellite catalog data, altitude groups, or current time in a city anywhere in the world.',
    },
  ];

  bool loadingLiveData = false;
  bool liveCatalogAvailable = false;
  bool catalogComplete = false;
  String dataStatus = 'Demo catalog';
  String? dataError;
  String? satelliteUpdatedAt;
  int visibleSatelliteLimit = 100;
  bool loadingWeather = false;
  String? weatherError;
  Map<String, dynamic>? weatherData;
  String? assistantMemoryError;
  List<String> assistantPrompts = const [
    'What is the weather in Tokyo, Japan?',
    'What time is it in Tokyo?',
    'Tell me about the ISS',
    'How many satellites are tracked?',
  ];

  List<Satellite> satellites = const [
    Satellite(
      name: 'ISS (ZARYA)',
      norad: 25544,
      latitude: 32.5,
      longitude: -76.4,
      altitude: 418,
      speed: 27600,
      category: 'Low',
      color: Color(0xFF39D2F8),
    ),
    Satellite(
      name: 'Hubble Space Telescope',
      norad: 20580,
      latitude: 18.2,
      longitude: -105.1,
      altitude: 535,
      speed: 27400,
      category: 'Low',
      color: Color(0xFF39D2F8),
    ),
    Satellite(
      name: 'STARLINK-30276',
      norad: 30276,
      latitude: 57.1,
      longitude: -32.8,
      altitude: 548,
      speed: 26700,
      category: 'Low',
      color: Color(0xFF39D2F8),
    ),
    Satellite(
      name: 'NOAA 20',
      norad: 43013,
      latitude: -21.4,
      longitude: 58.7,
      altitude: 824,
      speed: 25600,
      category: 'Low',
      color: Color(0xFF39D2F8),
    ),
    Satellite(
      name: 'GPS BIIR-2',
      norad: 24876,
      latitude: 12.8,
      longitude: 108.3,
      altitude: 20180,
      speed: 14000,
      category: 'Medium',
      color: Color(0xFFFFB84D),
    ),
    Satellite(
      name: 'GOES-16',
      norad: 41866,
      latitude: 0.1,
      longitude: -75.2,
      altitude: 35786,
      speed: 11000,
      category: 'High',
      color: Color(0xFFFF6677),
    ),
  ];

  @override
  void initState() {
    super.initState();
    globeRotation = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 36),
    )..repeat();
    _loadLiveCatalog();
    _loadIntelligence();
    _loadAssistantPrompts();
    dashboardRefreshTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      if (!mounted) return;
      if (!loadingLiveData) unawaited(_loadLiveCatalog());
      if (!loadingIntelligence) {
        unawaited(_loadIntelligence(
          latitude: monitorLatitude,
          longitude: monitorLongitude,
        ));
      }
    });
  }

  Future<void> _loadLiveCatalog() async {
    setState(() => loadingLiveData = true);
    try {
      final response = await http
          .get(_apiUri('/api/satellites'))
          .timeout(const Duration(seconds: 180));

      if (response.statusCode != 200) {
        throw Exception('Satellite service returned ${response.statusCode}.');
      }
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final records = decoded['satellites'] as List<dynamic>;
      final live = <Satellite>[];
      for (final record in records) {
        final item = record as Map<String, dynamic>;
        final norad = item['norad'] as int;
        final name = item['name'] as String;
        final latitude = (item['latitude'] as num).toDouble();
        final longitude = (item['longitude'] as num).toDouble();
        final altitude = (item['altitude_km'] as num).toDouble();
        final speed = (item['speed_kmh'] as num).toDouble();
        final rawCategory = item['category'] as String;
        final orbitClass = item['orbit_class'] as String? ?? 'Unknown';
        final periodMinutes = (item['period_min'] as num?)?.toDouble();
        final category =
            '${rawCategory[0]}${rawCategory.substring(1).toLowerCase()}';
        final color = category == 'Low'
            ? const Color(0xFF39D2F8)
            : category == 'Medium'
            ? const Color(0xFFFFB84D)
            : const Color(0xFFFF6677);
        live.add(
          Satellite(
            name: name,
            norad: norad,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            speed: speed,
            category: category,
            orbitClass: orbitClass,
            periodMinutes: periodMinutes,
            color: color,
          ),
        );
      }

      if (live.isEmpty) {
        throw Exception('Satellite service returned no positions.');
      }
      if (!mounted) return;
      setState(() {
        satellites = live;
        liveCatalogAvailable = true;
        catalogComplete = decoded['complete'] as bool? ?? false;
        selectedIndex = live.indexWhere(
          (satellite) => satellite.norad == 25544,
        );
        if (selectedIndex < 0) selectedIndex = 0;
        dataStatus = catalogComplete
            ? 'Live catalog · ${live.length} objects'
            : 'Partial catalog · ${live.length} objects';
        satelliteUpdatedAt = decoded['updated_at_utc'] as String?;
        dataError = decoded['warning'] as String?;
        visibleSatelliteLimit = 100;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        dataStatus = liveCatalogAvailable
            ? 'Refresh failed · showing last positions'
            : 'Live satellite feed unavailable';
        dataError = error.toString();
      });
    } finally {
      if (mounted) setState(() => loadingLiveData = false);
    }
  }

  Future<void> _loadIntelligence({double? latitude, double? longitude}) async {
    final selectedLatitude = latitude ?? monitorLatitude;
    final selectedLongitude = longitude ?? monitorLongitude;
    if (!mounted) return;
    setState(() {
      loadingIntelligence = true;
      intelligenceError = null;
    });
    try {
      final response = await http
          .get(
            _apiUri('/api/intelligence', {
              'latitude': selectedLatitude.toString(),
              'longitude': selectedLongitude.toString(),
            }),
          )
          .timeout(const Duration(seconds: 25));
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode != 200) {
        throw Exception(
          decoded['detail']?.toString() ?? 'Intelligence service error.',
        );
      }
      if (!mounted) return;
      setState(() {
        intelligenceData = decoded;
        monitorLatitude = selectedLatitude;
        monitorLongitude = selectedLongitude;
      });
    } catch (error) {
      if (mounted) setState(() => intelligenceError = error.toString());
    } finally {
      if (mounted) setState(() => loadingIntelligence = false);
    }
  }

  List<Satellite> get filtered {
    const globePointLimit = 1500;
    final candidates = altitudeFilter == 'All'
        ? satellites
        : satellites
              .where((satellite) => satellite.category == altitudeFilter)
              .toList();
    if (candidates.length <= globePointLimit) return candidates;

    final stride = (candidates.length / globePointLimit).ceil();
    final points = <Satellite>[
      for (var index = 0; index < candidates.length; index += stride)
        candidates[index],
    ];
    final selected = satellites[selectedIndex];
    if (!points.any((satellite) => satellite.norad == selected.norad) &&
        (altitudeFilter == 'All' || selected.category == altitudeFilter)) {
      points.add(selected);
    }
    return points;
  }

  Future<void> sendMessage([String? prompt]) async {
    final text = (prompt ?? chatController.text).trim();
    if (text.isEmpty || chatResponding) return;
    unawaited(_recordQuestionObservation(text));

    final weatherCity = _weatherCityInQuestion(text);
    if (weatherCity != null) {
      setState(() {
        messages.add({'role': 'user', 'text': text});
        messages.add({
          'role': 'assistant',
          'text': weatherCity.isEmpty
              ? 'Which city should I check? Include the country if the name is ambiguous.'
              : 'Checking the latest forecast for $weatherCity…',
        });
      });
      final responseIndex = messages.length - 1;
      chatController.clear();
      if (weatherCity.isEmpty) return;

      try {
        final result = await _requestWeather(weatherCity);
        final answer = _weatherAnswer(result);
        if (mounted) {
          setState(() => messages[responseIndex]['text'] = answer);
        }
      } catch (error) {
        if (mounted) {
          setState(() {
            messages[responseIndex]['text'] =
                'I could not load weather for $weatherCity. $error';
          });
        }
      }
      return;
    }

    final timeCity = _timeCityInQuestion(text);
    if (timeCity != null) {
      if (_timeZoneForQuestion(timeCity.toLowerCase()) != null) {
        final localAnswer = _answerQuestion(text);
        if (localAnswer != null) {
          setState(() {
            messages.add({'role': 'user', 'text': text});
            messages.add({'role': 'assistant', 'text': localAnswer});
          });
          chatController.clear();
          return;
        }
      }
      setState(() {
        messages.add({'role': 'user', 'text': text});
        messages.add({
          'role': 'assistant',
          'text': 'Looking up the time zone for $timeCity…',
        });
      });
      final responseIndex = messages.length - 1;
      chatController.clear();
      try {
        final locations = await _requestPlaces(timeCity);
        final answer = locations.isEmpty
            ? 'I could not find $timeCity. Include the city and country for a '
                  'more precise result.'
            : _timeAnswer(locations.first);
        if (mounted) {
          setState(() => messages[responseIndex]['text'] = answer);
        }
      } catch (error) {
        if (mounted) {
          setState(() {
            messages[responseIndex]['text'] =
                'I could not look up the time zone for $timeCity. $error';
          });
        }
      }
      return;
    }

    final localAnswer = _answerQuestion(text);
    if (localAnswer != null) {
      setState(() {
        messages.add({'role': 'user', 'text': text});
        messages.add({'role': 'assistant', 'text': localAnswer});
      });
      chatController.clear();
      return;
    }

    final currentMessages = <Map<String, String>>[
      ...messages,
      {'role': 'user', 'text': text},
    ];
    final conversation = currentMessages
        .skip(max(0, currentMessages.length - 12))
        .map(
          (message) => {'role': message['role']!, 'content': message['text']!},
        )
        .toList();
    setState(() {
      messages.add({'role': 'user', 'text': text});
      messages.add({'role': 'assistant', 'text': 'Thinking through that…'});
      chatResponding = true;
    });
    final responseIndex = messages.length - 1;
    chatController.clear();
    try {
      final answer = await _requestLocalAssistantReply(conversation);
      if (mounted) {
        setState(() => messages[responseIndex]['text'] = answer);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          messages[responseIndex]['text'] =
              'I could not get a local assistant reply. $error';
        });
      }
    } finally {
      if (mounted) setState(() => chatResponding = false);
    }
  }

  String? _timeCityInQuestion(String question) {
    if (!RegExp(r'\b(time|clock)\b', caseSensitive: false).hasMatch(question)) {
      return null;
    }
    final locationMatch = RegExp(
      r'\b(?:in|at|for)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(question);
    if (locationMatch == null) return null;

    final location = locationMatch
        .group(1)!
        .trim()
        .replaceAll(RegExp(r'[?!\.]+$'), '');
    if (location.contains('/')) return null;
    return location.replaceFirst(
      RegExp(
        r'\s+(today|tonight|tomorrow|right now|currently)$',
        caseSensitive: false,
      ),
      '',
    );
  }

  String _timeAnswer(WorldCity city) {
    final now = _timeForZone(city.timezone);
    return 'It is ${_formatTime(now)} on ${_formatDate(now)} in '
        '${city.label} (${city.timezone}).';
  }

  String? _weatherCityInQuestion(String question) {
    final hasWeatherIntent = RegExp(
      r'\b(weather|forecast|conditions|temperature|rain|wind|humidity|humid|snow|sunny)\b',
      caseSensitive: false,
    ).hasMatch(question);
    if (!hasWeatherIntent) return null;

    final locationMatch = RegExp(
      r'\b(?:in|for|at)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(question);
    if (locationMatch == null) return '';

    var city = locationMatch
        .group(1)!
        .trim()
        .replaceAll(RegExp(r'[?!\.]+$'), '');
    city = city.replaceFirst(
      RegExp(
        r'\s+(today|tonight|tomorrow|right now|currently)$',
        caseSensitive: false,
      ),
      '',
    );
    return city.trim();
  }

  Future<Map<String, dynamic>> _requestWeather(
    String city, {
    WorldCity? place,
  }) async {
    final query = <String, String>{'city': city};
    final latitude = place?.latitude;
    final longitude = place?.longitude;
    if (latitude != null && longitude != null) {
      query['latitude'] = latitude.toString();
      query['longitude'] = longitude.toString();
    }
    final response = await http
        .get(_apiUri('/api/weather', query))
        .timeout(const Duration(seconds: 20));
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    if (response.statusCode != 200) {
      throw Exception(
        decoded['detail']?.toString() ?? 'Weather service error.',
      );
    }
    return decoded;
  }

  Future<void> _recordQuestionObservation(String question) async {
    try {
      final response = await http
          .post(
            _apiUri('/api/chat/observe'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'question': question}),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        throw Exception(
          decoded['detail']?.toString() ?? 'Question memory service error.',
        );
      }
      if (mounted) setState(() => assistantMemoryError = null);
      unawaited(_loadAssistantPrompts());
    } catch (error) {
      if (mounted) {
        setState(() => assistantMemoryError = error.toString());
      }
    }
  }

  Future<void> _loadAssistantPrompts() async {
    try {
      final response = await http
          .get(_apiUri('/api/chat/trends'))
          .timeout(const Duration(seconds: 8));
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode != 200) {
        throw Exception(
          decoded['detail']?.toString() ?? 'Question memory service error.',
        );
      }
      final suggestions = (decoded['suggestions'] as List<dynamic>? ?? const [])
          .whereType<String>()
          .take(4)
          .toList();
      if (mounted && suggestions.isNotEmpty) {
        setState(() => assistantPrompts = suggestions);
      }
    } catch (error) {
      if (mounted) setState(() => assistantMemoryError = error.toString());
    }
  }

  Future<String> _requestLocalAssistantReply(
    List<Map<String, String>> conversation,
  ) async {
    final selected = satellites[selectedIndex];
    final context = jsonEncode({
      'utc_now': DateTime.now().toUtc().toIso8601String(),
      'catalog_status': !liveCatalogAvailable
          ? 'demo data only'
          : catalogComplete
          ? 'all configured groups loaded'
          : 'partial catalog',
      'catalog_count': satellites.length,
      'catalog_updated_at_utc': satelliteUpdatedAt,
      'selected_timezone': selectedTimeZoneId,
      'selected_object': {
        'name': selected.name,
        'norad': selected.norad,
        'latitude': selected.latitude,
        'longitude': selected.longitude,
        'altitude_km': selected.altitude,
        'category': selected.category,
      },
    });
    final response = await http
        .post(
          _apiUri('/api/chat'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'messages': conversation, 'context': context}),
        )
        .timeout(const Duration(seconds: 180));
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    if (response.statusCode != 200) {
      throw Exception(decoded['detail']?.toString() ?? 'AI service error.');
    }
    final reply = decoded['reply'] as String?;
    if (reply == null || reply.trim().isEmpty) {
      throw Exception('AI service returned an empty answer.');
    }
    return reply;
  }

  Future<List<WorldCity>> _requestPlaces(String query) async {
    final response = await http
        .get(_apiUri('/api/places', {'q': query}))
        .timeout(const Duration(seconds: 12));
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    if (response.statusCode != 200) {
      throw Exception(decoded['detail']?.toString() ?? 'Place search failed.');
    }

    final results = decoded['results'] as List<dynamic>? ?? const [];
    return [
      for (final item in results)
        if (item is Map<String, dynamic> &&
            item['name'] is String &&
            item['timezone'] is String &&
            tz.timeZoneDatabase.locations.containsKey(item['timezone']))
          WorldCity.fromJson(item),
    ];
  }

  Future<Iterable<WorldCity>> _cityOptions(String value) async {
    final query = value.trim();
    final requestId = ++citySearchGeneration;
    if (query.length < 2) return const [];

    final localMatches = timeZoneChoices
        .where(
          (choice) =>
              choice.id.toLowerCase().contains(query.toLowerCase()) ||
              choice.label.toLowerCase().contains(query.toLowerCase()),
        )
        .take(8)
        .map(WorldCity.fromTimeZone)
        .toList();

    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (requestId != citySearchGeneration) return const [];

    try {
      final remoteMatches = await _requestPlaces(query);
      if (!mounted || requestId != citySearchGeneration) return const [];
      if (placeSearchError != null) {
        setState(() => placeSearchError = null);
      }

      final options = <WorldCity>[...localMatches];
      for (final city in remoteMatches) {
        if (!options.any(
          (existing) =>
              existing.timezone == city.timezone &&
              existing.label == city.label,
        )) {
          options.add(city);
        }
      }
      return options.take(12);
    } catch (error) {
      if (mounted && requestId == citySearchGeneration) {
        setState(() => placeSearchError = error.toString());
      }
      return localMatches;
    }
  }

  Future<void> _loadWeather(String? city, {WorldCity? place}) async {
    final query = (city ?? weatherAutocompleteController?.text ?? '').trim();
    if (query.isEmpty) {
      setState(() => weatherError = 'Enter a city and country to search.');
      return;
    }

    setState(() {
      loadingWeather = true;
      weatherError = null;
    });
    try {
      final result = await _requestWeather(query, place: place);
      if (!mounted) return;
      setState(() {
        weatherData = result;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => weatherError = error.toString());
    } finally {
      if (mounted) setState(() => loadingWeather = false);
    }
  }

  String _weatherAnswer(Map<String, dynamic> data) {
    final location = data['location'] as Map<String, dynamic>;
    final current = data['current'] as Map<String, dynamic>;
    final units = data['units'] as Map<String, dynamic>;
    final place = [
      location['name'],
      location['admin1'],
      location['country'],
    ].whereType<String>().where((part) => part.isNotEmpty).toSet().join(', ');
    return '$place: ${current['description']}, '
        '${current['temperature_2m']} ${units['temperature']}; '
        'feels like ${current['apparent_temperature']} ${units['temperature']}; '
        'humidity ${current['relative_humidity_2m']}%; '
        'wind ${current['wind_speed_10m']} ${units['wind_speed']}. '
        'Updated ${current['time']} local time (Open-Meteo).';
  }

  List<Map<String, dynamic>> _intelligenceRecords(String key) {
    final values = intelligenceData?[key] as List<dynamic>? ?? const [];
    return values.whereType<Map<String, dynamic>>().toList();
  }

  Widget _intelligenceMetric(String label, String value, IconData icon) {
    return Container(
      constraints: const BoxConstraints(minWidth: 150),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF101827),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF26364D)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: const Color(0xFF64D8FF)),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(
                label,
                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildIntelligencePage() {
    final data = intelligenceData;
    final spaceWeather =
        data?['space_weather'] as Map<String, dynamic>? ?? const {};
    final airQuality =
        data?['air_quality'] as Map<String, dynamic>? ?? const {};
    final sourceStatuses = data?['sources'] as List<dynamic>? ?? const [];
    final quakes = _intelligenceRecords('earthquakes');
    final events = _intelligenceRecords('natural_events');
    final asteroids = _intelligenceRecords('near_earth_objects');
    final launches = _intelligenceRecords('launches');
    final kp = spaceWeather['kp_index'] as num?;
    final solarWind = spaceWeather['solar_wind_speed_kms'] as num?;
    final xray = spaceWeather['xray_flux_w_m2'] as num?;
    final aqi = airQuality['european_aqi'] as num?;
    final pm25 = airQuality['pm2_5'] as num?;
    final pm10 = airQuality['pm10'] as num?;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _infoPanel(
          'Civilian research view of live public observations and schedules. '
          'A provider can be unavailable independently; every result is '
          'reported with source status. These feeds are not certified warnings '
          'or operational safety data.',
          icon: Icons.policy_outlined,
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF101827),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFF26364D)),
          ),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              const Text(
                'Regional observations',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              SizedBox(
                width: 120,
                child: TextField(
                  key: const Key('intelligence-latitude'),
                  controller: monitorLatitudeController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Latitude',
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(
                width: 120,
                child: TextField(
                  key: const Key('intelligence-longitude'),
                  controller: monitorLongitudeController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Longitude',
                    isDense: true,
                  ),
                ),
              ),
              FilledButton.icon(
                key: const Key('intelligence-refresh'),
                onPressed: loadingIntelligence
                    ? null
                    : () {
                        final latitude =
                            double.tryParse(monitorLatitudeController.text);
                        final longitude =
                            double.tryParse(monitorLongitudeController.text);
                        if (latitude == null ||
                            longitude == null ||
                            latitude < -90 ||
                            latitude > 90 ||
                            longitude < -180 ||
                            longitude > 180) {
                          setState(
                            () => intelligenceError =
                                'Enter latitude from -90 to 90 and longitude from -180 to 180.',
                          );
                          return;
                        }
                        _loadIntelligence(
                          latitude: latitude,
                          longitude: longitude,
                        );
                      },
                icon: loadingIntelligence
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: const Text('Refresh'),
              ),
            ],
          ),
        ),
        if (intelligenceError != null) ...[
          const SizedBox(height: 10),
          Text(
            'Intelligence refresh failed: $intelligenceError',
            style: const TextStyle(color: Color(0xFFFF8A8A)),
          ),
        ],
        const SizedBox(height: 10),
        Text(
          data == null
              ? 'Waiting for first source check…'
              : 'Last checked ${data['updated_at_utc'] ?? 'unknown'} · '
                    '10-minute refresh interval',
          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
        ),
        if (sourceStatuses.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in sourceStatuses.whereType<Map<String, dynamic>>())
                Chip(
                  avatar: Icon(
                    item['status'] == 'online'
                        ? Icons.check_circle
                        : Icons.error_outline,
                    size: 16,
                    color: item['status'] == 'online'
                        ? const Color(0xFF35D39C)
                        : const Color(0xFFFF8A8A),
                  ),
                  label: Text(
                    '${item['name']}: ${item['status']}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  backgroundColor: const Color(0xFF101827),
                  side: const BorderSide(color: Color(0xFF26364D)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 18),
        const Text(
          'Space weather observations · NOAA SWPC / GOES',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _intelligenceMetric(
              'Planetary K-index',
              kp == null ? 'Unavailable' : kp.toStringAsFixed(1),
              Icons.bolt,
            ),
            _intelligenceMetric(
              'Solar wind speed',
              solarWind == null
                  ? 'Unavailable'
                  : '${solarWind.toStringAsFixed(0)} km/s',
              Icons.air,
            ),
            _intelligenceMetric(
              'GOES ${spaceWeather['xray_energy_band'] ?? 'X-ray'} flux',
              xray == null ? 'Unavailable' : '${xray.toStringAsExponential(2)} W/m²',
              Icons.wb_sunny_outlined,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Observation times (UTC): K-index ${spaceWeather['kp_time'] ?? 'unavailable'} · '
          'solar wind ${spaceWeather['solar_wind_time'] ?? 'unavailable'} · '
          'X-ray ${spaceWeather['xray_time'] ?? 'unavailable'}.',
          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
        ),
        const SizedBox(height: 18),
        const Text(
          'Regional air quality · Open-Meteo',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _intelligenceMetric(
              'European AQI',
              aqi == null ? 'Unavailable' : aqi.toStringAsFixed(0),
              Icons.air_rounded,
            ),
            _intelligenceMetric(
              'PM2.5',
              pm25 == null ? 'Unavailable' : '${pm25.toStringAsFixed(1)} µg/m³',
              Icons.grain,
            ),
            _intelligenceMetric(
              'PM10',
              pm10 == null ? 'Unavailable' : '${pm10.toStringAsFixed(1)} µg/m³',
              Icons.blur_on,
            ),
          ],
        ),
        const SizedBox(height: 18),
        _buildIntelligenceList(
          'USGS earthquakes · past 24 hours',
          quakes,
          (item) =>
              'M${item['magnitude'] ?? 'n/a'} · ${item['place'] ?? 'Location unavailable'}',
          (item) =>
              'Depth ${item['depth_km'] ?? 'n/a'} km · ${item['time_utc'] ?? 'time unavailable'}',
          emptyText: 'No earthquake records returned by USGS.',
        ),
        const SizedBox(height: 14),
        _buildIntelligenceList(
          'NASA EONET open natural events · past 30 days',
          events,
          (item) => item['title']?.toString() ?? 'Unspecified event',
          (item) =>
              '${(item['categories'] as List<dynamic>? ?? const []).join(', ')} · '
              '${item['observed_at'] ?? 'observation date unavailable'}',
          emptyText: 'No open event records returned by NASA EONET.',
        ),
        const SizedBox(height: 14),
        _buildIntelligenceList(
          'NASA near-Earth object close approaches · 7 days',
          asteroids,
          (item) =>
              '${item['name'] ?? 'Unnamed object'} · '
              '${item['is_potentially_hazardous'] == true ? 'NASA hazard classification: potentially hazardous' : 'NASA hazard classification: not flagged'}',
          (item) =>
              'Approach ${item['close_approach_date'] ?? 'date unavailable'} · '
              '${item['miss_distance_km'] ?? 'distance unavailable'} km',
          emptyText: 'No NEO records returned. This is not a collision warning.',
        ),
        const SizedBox(height: 14),
        _buildIntelligenceList(
          'Publicly scheduled launches',
          launches,
          (item) => item['name']?.toString() ?? 'Unspecified launch',
          (item) =>
              '${item['net'] ?? 'Time unannounced'} · '
              '${item['status'] ?? 'Status unreported'} · '
              '${item['location'] ?? 'Launch location unreported'}',
          emptyText: 'No upcoming launch records returned by the provider.',
        ),
      ],
    );
  }

  Widget _buildIntelligenceList(
    String title,
    List<Map<String, dynamic>> records,
    String Function(Map<String, dynamic>) headline,
    String Function(Map<String, dynamic>) detail, {
    required String emptyText,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: const Color(0xFF101827),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF26364D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          if (records.isEmpty)
            Text(emptyText, style: const TextStyle(color: Color(0xFF94A3B8)))
          else
            for (final record in records.take(8))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(headline(record)),
                    const SizedBox(height: 2),
                    Text(
                      detail(record),
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildWeatherPage() {
    final weather = weatherData;
    final current = weather?['current'] as Map<String, dynamic>?;
    final location = weather?['location'] as Map<String, dynamic>?;
    final daily = weather?['daily'] as Map<String, dynamic>?;
    final units = weather?['units'] as Map<String, dynamic>?;
    final codes = daily?['weather_code'] as List<dynamic>? ?? const [];
    final descriptions = daily?['descriptions'] as List<dynamic>? ?? const [];
    final dates = daily?['time'] as List<dynamic>? ?? const [];
    final highs = daily?['temperature_2m_max'] as List<dynamic>? ?? const [];
    final lows = daily?['temperature_2m_min'] as List<dynamic>? ?? const [];
    final rainChance =
        daily?['precipitation_probability_max'] as List<dynamic>? ?? const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _infoPanel(
          'Search a city anywhere in the world for current conditions and a '
          'three-day forecast. Weather data is provided by Open-Meteo.',
          icon: Icons.cloud_outlined,
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Autocomplete<WorldCity>(
                displayStringForOption: (city) => city.label,
                optionsBuilder: (value) => _cityOptions(value.text),
                fieldViewBuilder:
                    (context, controller, focusNode, onFieldSubmitted) {
                      weatherAutocompleteController = controller;
                      return TextField(
                        key: const Key('weather-city-search'),
                        controller: controller,
                        focusNode: focusNode,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _loadWeather(controller.text),
                        decoration: InputDecoration(
                          hintText:
                              'City and country (for example: Tokyo, Japan)',
                          prefixIcon: const Icon(Icons.location_city),
                          filled: true,
                          fillColor: const Color(0xFF101827),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      );
                    },
                onSelected: (city) => _loadWeather(city.label, place: city),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: loadingWeather
                  ? null
                  : () => _loadWeather(weatherAutocompleteController?.text),
              icon: loadingWeather
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.search),
              label: const Text('Get weather'),
            ),
          ],
        ),
        if (placeSearchError != null) ...[
          const SizedBox(height: 8),
          Text(
            'City suggestions unavailable: $placeSearchError',
            style: const TextStyle(color: Color(0xFFFF8A8A), fontSize: 12),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          children: [
            for (final city in [
              'Tokyo, Japan',
              'London, United Kingdom',
              'Nairobi, Kenya',
              'New York, United States',
            ])
              ActionChip(
                label: Text(city),
                onPressed: loadingWeather ? null : () => _loadWeather(city),
              ),
          ],
        ),
        if (loadingWeather) ...[
          const SizedBox(height: 18),
          const Center(child: CircularProgressIndicator()),
        ],
        if (weatherError != null) ...[
          const SizedBox(height: 14),
          _infoPanel(
            'Weather lookup failed: $weatherError',
            icon: Icons.error_outline,
          ),
        ],
        if (weather != null && current != null && location != null) ...[
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF12324A), Color(0xFF101827)],
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF26364D)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${location['name']}, ${location['country']}',
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  '${location['timezone']} · Updated ${current['time']} local time',
                  style: const TextStyle(color: Color(0xFFB9C4D4)),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Icon(
                      _weatherIcon(current['weather_code'] as int?),
                      size: 44,
                      color: const Color(0xFF64D8FF),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${current['temperature_2m']} ${units?['temperature']}',
                            style: const TextStyle(
                              fontSize: 32,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            current['description']?.toString() ??
                                'Current conditions',
                            style: const TextStyle(color: Color(0xFFB9C4D4)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _infoChip(
                      'Feels like',
                      '${current['apparent_temperature']} ${units?['temperature']}',
                    ),
                    _infoChip(
                      'Humidity',
                      '${current['relative_humidity_2m']}%',
                    ),
                    _infoChip(
                      'Wind',
                      '${current['wind_speed_10m']} ${units?['wind_speed']}',
                    ),
                    _infoChip(
                      'Precipitation',
                      '${current['precipitation']} mm',
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Three-day outlook',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          for (var index = 0; index < dates.length; index++)
            Card(
              color: const Color(0xFF101827),
              child: ListTile(
                leading: Icon(
                  _weatherIcon(
                    index < codes.length ? codes[index] as int? : null,
                  ),
                  color: const Color(0xFF64D8FF),
                ),
                title: Text(
                  '${dates[index]} · ${index < descriptions.length ? descriptions[index] : 'Forecast'}',
                ),
                subtitle: Text(
                  'High ${index < highs.length ? highs[index] : '—'}° · '
                  'Low ${index < lows.length ? lows[index] : '—'}° · '
                  'Rain chance ${index < rainChance.length ? rainChance[index] : '—'}%',
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              'Source: ${weather['source']}',
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
            ),
          ),
        ],
      ],
    );
  }

  IconData _weatherIcon(int? code) {
    if (code == null) return Icons.cloud_outlined;
    if (code == 0 || code == 1) return Icons.wb_sunny_outlined;
    if (code == 45 || code == 48) return Icons.foggy;
    if (code >= 71 && code <= 86) return Icons.ac_unit;
    if (code >= 95) return Icons.thunderstorm_outlined;
    if (code >= 51 && code <= 82) return Icons.umbrella_outlined;
    return Icons.cloud_outlined;
  }

  String? _answerQuestion(String question) {
    final normalized = question.toLowerCase();
    final requestedZone = _timeZoneForQuestion(normalized);

    final asksForCurrentTime = RegExp(
      r"\b(what time is it|what is the time|what's the time|current time|current date|date today)\b",
    ).hasMatch(normalized);
    if (requestedZone != null ||
        asksForCurrentTime ||
        (_containsAny(normalized, ['time', 'clock', 'date']) &&
            _containsAny(normalized, ['here', 'local', 'now', 'city']))) {
      final zoneId = requestedZone ?? selectedTimeZoneId;
      final now = _timeForZone(zoneId);
      final zoneName = zoneId == null
          ? 'your device local time'
          : TimeZoneChoice(zoneId).label;
      return 'It is ${_formatTime(now)} on ${_formatDate(now)} in $zoneName.';
    }

    if (RegExp(r'^(hello|hi|hey)\b').hasMatch(normalized)) {
      return 'Hi! Ask me about a satellite by name or NORAD ID, catalog totals, altitude groups, city time, or why live pass predictions are unavailable.';
    }

    Satellite? mentionedSatellite;
    if (_containsAny(normalized, [
      'selected',
      'this satellite',
      'its details',
    ])) {
      mentionedSatellite = satellites[selectedIndex];
    } else {
      for (final satellite in satellites) {
        if (satelliteNameMatchesQuestion(satellite.name, normalized) ||
            RegExp('\\b${satellite.norad}\\b').hasMatch(normalized)) {
          mentionedSatellite = satellite;
          break;
        }
      }
    }

    if (mentionedSatellite != null &&
        _containsAny(normalized, [
          'where',
          'position',
          'location',
          'coordinates',
        ])) {
      if (!liveCatalogAvailable) {
        return 'A live position is not available right now. The demo '
            'coordinates for ${mentionedSatellite.name} (NORAD '
            '${mentionedSatellite.norad}) are '
            '${mentionedSatellite.latitude.toStringAsFixed(2)}° latitude, '
            '${mentionedSatellite.longitude.toStringAsFixed(2)}° longitude; '
            'these are not current measurements.';
      }
      return 'The latest propagated position for ${mentionedSatellite.name} '
          '(NORAD ${mentionedSatellite.norad}) is '
          '${mentionedSatellite.latitude.toStringAsFixed(2)}° latitude, '
          '${mentionedSatellite.longitude.toStringAsFixed(2)}° longitude, '
          'at ${mentionedSatellite.altitude.toStringAsFixed(0)} km altitude '
          'and ${mentionedSatellite.speed.toStringAsFixed(0)} km/h. '
          'Position source: CelesTrak TLE'
          '${satelliteUpdatedAt == null ? '.' : ' updated $satelliteUpdatedAt UTC.'}';
    }

    if (mentionedSatellite != null ||
        _containsAny(normalized, [
          'satellite details',
          'selected satellite',
          'tell me about',
        ])) {
      final satellite = mentionedSatellite ?? satellites[selectedIndex];
      final position = liveCatalogAvailable
          ? 'Its latest propagated position is '
                '${satellite.latitude.toStringAsFixed(2)}° latitude, '
                '${satellite.longitude.toStringAsFixed(2)}° longitude. '
          : 'Live position data is currently unavailable. ';
      return '${satellite.name} (NORAD ${satellite.norad}) is in the '
          '${satellite.category.toLowerCase()}-orbit group at '
          '${satellite.altitude.toStringAsFixed(0)} km altitude. $position'
          'The app does not calculate visibility or pass times for a ground location.';
    }

    if (_containsAny(normalized, [
      'overhead',
      'visible',
      'pass time',
      'passes',
    ])) {
      return 'Live satellite positions are available, but this app does not '
          'yet calculate which satellites are visible or when they pass over '
          'a specific ground location.';
    }

    if (_containsAny(normalized, ['how many', 'count', 'catalog', 'tracked'])) {
      final low = satellites
          .where((satellite) => satellite.category == 'Low')
          .length;
      final medium = satellites
          .where((satellite) => satellite.category == 'Medium')
          .length;
      final high = satellites
          .where((satellite) => satellite.category == 'High')
          .length;
      return 'The loaded catalog has ${satellites.length} objects: $low low-orbit, $medium medium-orbit, and $high high-orbit entries.';
    }

    if (_containsAny(normalized, ['altitude', 'orbit group', 'category'])) {
      final low = satellites
          .where((satellite) => satellite.category == 'Low')
          .length;
      final medium = satellites
          .where((satellite) => satellite.category == 'Medium')
          .length;
      final high = satellites
          .where((satellite) => satellite.category == 'High')
          .length;
      return 'For this dashboard, Low means below 2,000 km, Medium means 2,000–34,999 km, and High means 35,000 km or above. Current catalog counts: Low $low, Medium $medium, High $high.';
    }

    if (_containsAny(normalized, ['help', 'what can you do', 'suggest'])) {
      return 'Try: “What is the weather in Tokyo, Japan?”, “What time is it in London?”, “How many satellites are in the catalog?”, or “Tell me about the ISS”. Weather and orbital data require the live service; I’ll tell you if it is unavailable.';
    }

    if (requestedZone != null) {
      final now = _timeForZone(requestedZone);
      return 'It is ${_formatTime(now)} on ${_formatDate(now)} in ${TimeZoneChoice(requestedZone).label}.';
    }

    return null;
  }

  String? _timeZoneForQuestion(String question) {
    for (final choice in timeZoneChoices) {
      final city = choice.id.split('/').last.toLowerCase().replaceAll('_', ' ');
      if (city.length > 2 && question.contains(city)) return choice.id;
    }
    return null;
  }

  bool _containsAny(String text, List<String> words) =>
      words.any(text.contains);

  DateTime _timeForZone(String? id) {
    if (id == null) return DateTime.now();
    return tz.TZDateTime.from(DateTime.now().toUtc(), tz.getLocation(id));
  }

  String _formatTime(DateTime time) =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}';

  String _formatDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    dashboardRefreshTimer.cancel();
    globeRotation.dispose();
    chatController.dispose();
    monitorLatitudeController.dispose();
    monitorLongitudeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 800;
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: compact ? _buildMobileLayout() : _buildDesktopLayout(),
            ),
            if (activePage != 4)
              Positioned(
                right: compact ? 12 : 24,
                bottom: compact ? 78 : 24,
                child: FloatingActionButton.extended(
                  key: const Key('global-assistant-button'),
                  onPressed: _openAssistant,
                  icon: const Icon(Icons.chat_bubble_outline),
                  label: const Text('Ask Sky'),
                  backgroundColor: const Color(0xFF64D8FF),
                  foregroundColor: const Color(0xFF07111D),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _openAssistant() {
    setState(() => activePage = 4);
  }

  Widget _buildDesktopLayout() {
    return Row(
      children: [
        _buildSidebar(),
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _buildHeader()),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                sliver: SliverToBoxAdapter(child: _buildActivePageContent()),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMobileLayout() {
    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _buildHeader()),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                sliver: SliverToBoxAdapter(child: _buildActivePageContent()),
              ),
            ],
          ),
        ),
        _buildMobileNav(),
      ],
    );
  }

  Widget _buildActivePageContent() {
    switch (activePage) {
      case 1:
        return Column(
          children: [
            SizedBox(
              height: MediaQuery.sizeOf(context).width < 800 ? 420 : 620,
              child: _buildGlobeCard(),
            ),
            const SizedBox(height: 16),
            _selectedCard(satellites[selectedIndex]),
          ],
        );
      case 2:
        return _buildSatelliteDirectory();
      case 3:
        return _buildWorldClockPage();
      case 4:
        return _buildChat();
      case 5:
        return _buildWeatherPage();
      case 6:
        return _buildIntelligencePage();
      default:
        return Column(
          children: [
            _buildMetrics(),
            const SizedBox(height: 18),
            SizedBox(
              height: MediaQuery.sizeOf(context).width < 800 ? 420 : 520,
              child: _buildGlobeCard(),
            ),
            const SizedBox(height: 18),
            _buildLowerGrid(),
            const SizedBox(height: 18),
            _buildChat(),
          ],
        );
    }
  }

  Widget _buildSidebar() {
    return Container(
      width: 220,
      decoration: const BoxDecoration(
        color: Color(0xFF0D1320),
        border: Border(right: BorderSide(color: Color(0xFF202A3A))),
      ),
      child: Column(
        children: [
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF64D8FF), Color(0xFF8B5CF6)],
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.satellite_alt, color: Colors.white),
                ),
                const SizedBox(width: 8),
                const Text(
                  'SKY\nINTELLIGENCE',
                  style: TextStyle(
                    height: 1.05,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 32),
          _navItem(Icons.grid_view_rounded, 'Overview', 0),
          _navItem(Icons.public, 'Live globe', 1),
          _navItem(Icons.satellite_alt, 'Satellites', 2),
          _navItem(Icons.public, 'World clock', 3),
          _navItem(Icons.chat_bubble_outline, 'Assistant', 4),
          _navItem(Icons.cloud_outlined, 'Weather', 5),
          _navItem(Icons.radar, 'Space & Earth', 6),
          const Spacer(),
          Container(
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF151F31),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF26364D)),
            ),
            child: const Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: Color(0xFF64D8FF),
                  child: Icon(Icons.person, size: 18, color: Color(0xFF07111D)),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Mission User',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        'Analyst',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF94A3B8),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _navItem(IconData icon, String label, int pageIndex) {
    final active = activePage == pageIndex;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => activePage = pageIndex),
        child: Container(
          height: 48,
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: active ? const Color(0xFF17233A) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: active
                ? const Border(
                    left: BorderSide(color: Color(0xFF64D8FF), width: 3),
                  )
                : null,
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: active
                    ? const Color(0xFF64D8FF)
                    : const Color(0xFF8995A8),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? Colors.white : const Color(0xFF8995A8),
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final pageCopy = switch (activePage) {
      1 => (
        'Live orbital globe',
        'Explore satellite tracks and select an object',
      ),
      2 => ('Satellite directory', 'Browse and select catalog objects'),
      3 => ('World clock', 'Current local time by city and time zone'),
      4 => ('Sky Assistant', 'Ask questions about the dashboard'),
      5 => ('Worldwide weather', 'Current conditions and forecast by city'),
      6 => (
        'Space & Earth intelligence',
        'Public space-weather, natural-event, and environmental observations',
      ),
      _ => (
        'Orbital Command Center',
        'Live satellite intelligence and ground tracking',
      ),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final title = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pageCopy.$1,
                    style: const TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    pageCopy.$2,
                    style: const TextStyle(color: Color(0xFF94A3B8)),
                  ),
                ],
              );
              final liveStatus = Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: const BoxDecoration(
                      color: Color(0xFF35D39C),
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(color: Color(0xFF35D39C), blurRadius: 10),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      loadingLiveData ? 'Loading catalog...' : dataStatus,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFB9C4D4),
                        fontSize: 13,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: dataError == null
                        ? 'Refresh live catalog'
                        : 'Live feed error: $dataError',
                    onPressed: loadingLiveData ? null : _loadLiveCatalog,
                    icon: loadingLiveData
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 18),
                  ),
                ],
              );

              if (constraints.maxWidth < 700) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [title, const SizedBox(height: 8), liveStatus],
                );
              }
              return Row(
                children: [
                  Expanded(child: title),
                  SizedBox(width: 280, child: liveStatus),
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          WorldClock(
            timeZoneId: selectedTimeZoneId,
            locationLabel: selectedTimeZoneLabel,
          ),
        ],
      ),
    );
  }

  Widget _buildMetrics() {
    final items = [
      (
        'Tracked',
        satellites.length.toString(),
        Icons.satellite_alt,
        const Color(0xFF64D8FF),
      ),
      (
        'In orbit',
        satellites
            .where((satellite) => satellite.category != 'High')
            .length
            .toString(),
        Icons.public,
        const Color(0xFF8B5CF6),
      ),
      (
        'Catalog objects',
        satellites.length.toString(),
        Icons.place,
        const Color(0xFF35D39C),
      ),
      (
        'Low altitude',
        satellites
            .where((satellite) => satellite.category == 'Low')
            .length
            .toString(),
        Icons.notifications_active,
        const Color(0xFFFFB84D),
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final count = constraints.maxWidth < 650 ? 2 : 4;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: count,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: constraints.maxWidth < 650 ? 1.55 : 2.15,
          ),
          itemCount: items.length,
          itemBuilder: (_, index) {
            final item = items[index];
            return Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF101827),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF202A3A)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: item.$4.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(item.$3, color: item.$4),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.$2,
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          item.$1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _selectSatelliteAt(Offset position, Size size) {
    final painter = GlobePainter(
      satellites: filtered,
      selectedNorad: satellites[selectedIndex].norad,
      rotation: globeRotation.value * 2 * pi + dragRotation,
    );
    final norad = painter.hitTestSatellite(position, size);
    if (norad == null) return;

    final index = satellites.indexWhere(
      (satellite) => satellite.norad == norad,
    );
    if (index >= 0 && index != selectedIndex) {
      setState(() => selectedIndex = index);
    }
  }

  Widget _buildGlobeCard() {
    final globePoints = filtered;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0B1120),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF202A3A)),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => _selectSatelliteAt(
            details.localPosition,
            Size(constraints.maxWidth, constraints.maxHeight),
          ),
          onPanUpdate: (details) {
            setState(() => dragRotation += details.delta.dx / 120);
          },
          child: Stack(
            children: [
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: globeRotation,
                  builder: (context, child) => CustomPaint(
                    painter: GlobePainter(
                      satellites: globePoints,
                      selectedNorad: satellites[selectedIndex].norad,
                      rotation: globeRotation.value * 2 * pi + dragRotation,
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 18,
                left: 18,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'LIVE ORBITAL VIEW',
                      style: TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      satellites[selectedIndex].name,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Showing ${globePoints.length} sampled positions of '
                      '${satellites.length} objects',
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                top: 14,
                right: 14,
                child: PopupMenuButton<String>(
                  onSelected: (value) => setState(() => altitudeFilter = value),
                  itemBuilder: (_) => ['All', 'Low', 'Medium', 'High']
                      .map(
                        (value) => PopupMenuItem(
                          value: value,
                          child: Text('$value altitude'),
                        ),
                      )
                      .toList(),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF151F31),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: const Color(0xFF26364D)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '$altitudeFilter altitude',
                          style: const TextStyle(fontSize: 12),
                        ),
                        const SizedBox(width: 5),
                        const Icon(Icons.keyboard_arrow_down, size: 16),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 18,
                bottom: 18,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xCC101827),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF26364D)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.rotate_90_degrees_ccw,
                        size: 15,
                        color: Color(0xFF64D8FF),
                      ),
                      SizedBox(width: 6),
                      Text(
                        'Auto-rotating · drag to turn',
                        style: TextStyle(fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSatelliteDirectory() {
    final query = satelliteQuery.trim().toLowerCase();
    final matches = <(int, Satellite)>[];
    var matchCount = 0;
    for (var index = 0; index < satellites.length; index++) {
      final satellite = satellites[index];
      if (satellite.name.toLowerCase().contains(query) ||
          satellite.norad.toString().contains(query)) {
        matchCount++;
        if (matches.length < visibleSatelliteLimit) {
          matches.add((index, satellite));
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const Key('satellite-search'),
          onChanged: (value) => setState(() {
            satelliteQuery = value;
            visibleSatelliteLimit = 100;
          }),
          decoration: InputDecoration(
            hintText: 'Search name or NORAD ID',
            prefixIcon: const Icon(Icons.search),
            filled: true,
            fillColor: const Color(0xFF101827),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '$matchCount objects in the loaded catalog',
          style: const TextStyle(color: Color(0xFF94A3B8)),
        ),
        const SizedBox(height: 10),
        if (matches.isEmpty)
          _infoPanel('No satellites match that search.')
        else
          for (final entry in matches)
            Card(
              color: const Color(0xFF101827),
              child: ListTile(
                leading: Icon(Icons.satellite_alt, color: entry.$2.color),
                title: Text(entry.$2.name),
                subtitle: Text(
                  'NORAD ${entry.$2.norad} · '
                  '${entry.$2.orbitClass == 'Unknown' ? '${entry.$2.category} altitude group' : entry.$2.orbitClass}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => setState(() {
                  selectedIndex = entry.$1;
                  activePage = 1;
                }),
              ),
            ),
        if (matches.length < matchCount)
          Center(
            child: OutlinedButton(
              onPressed: () => setState(() {
                visibleSatelliteLimit += 100;
              }),
              child: Text(
                'Load more (${matchCount - matches.length} remaining)',
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildWorldClockPage() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _infoPanel(
          'Choose any city or time zone in the IANA world database. '
          'The clock updates every second and follows local daylight-saving rules.',
          icon: Icons.public,
        ),
        const SizedBox(height: 16),
        const Text(
          'Find a city or country',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 8),
        Autocomplete<WorldCity>(
          displayStringForOption: (city) => city.label,
          optionsBuilder: (value) => _cityOptions(value.text),
          onSelected: (city) {
            setState(() {
              selectedTimeZoneId = city.timezone;
              selectedTimeZoneLabel = city.label;
            });
          },
          fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
            return TextField(
              key: const Key('world-timezone-search'),
              controller: controller,
              focusNode: focusNode,
              onSubmitted: (_) => onFieldSubmitted(),
              decoration: InputDecoration(
                hintText: 'Search city, country, or time zone',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: const Color(0xFF101827),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            );
          },
        ),
        if (placeSearchError != null) ...[
          const SizedBox(height: 8),
          Text(
            'City suggestions unavailable: $placeSearchError',
            style: const TextStyle(color: Color(0xFFFF8A8A), fontSize: 12),
          ),
        ],
        const SizedBox(height: 16),
        WorldClock(
          timeZoneId: selectedTimeZoneId,
          locationLabel: selectedTimeZoneLabel,
        ),
      ],
    );
  }

  Widget _infoPanel(String text, {IconData icon = Icons.info_outline}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFF101827),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF26364D)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: const Color(0xFF64D8FF)),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(height: 1.5))),
        ],
      ),
    );
  }

  Widget _buildLowerGrid() {
    final compact = MediaQuery.sizeOf(context).width < 650;
    final selected = satellites[selectedIndex];
    final maryland = satellites.take(4).toList();
    if (compact) {
      return Column(
        children: [
          _selectedCard(selected),
          const SizedBox(height: 14),
          _catalogWatchCard(maryland),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _selectedCard(selected)),
        const SizedBox(width: 14),
        Expanded(child: _catalogWatchCard(maryland)),
      ],
    );
  }

  Widget _selectedCard(Satellite selected) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF101827),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF202A3A)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Selected satellite',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: selected.color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.satellite_alt, color: selected.color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      selected.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      'NORAD ${selected.norad}',
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _infoChip(
                'Altitude',
                '${selected.altitude.toStringAsFixed(0)} km',
              ),
              _infoChip('Speed', '${selected.speed.toStringAsFixed(0)} km/h'),
              _infoChip(
                'Orbit',
                selected.orbitClass == 'Unknown'
                    ? selected.category
                    : selected.orbitClass,
              ),
              if (selected.periodMinutes case final period?)
                _infoChip('Period', '${period.toStringAsFixed(1)} min'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _catalogWatchCard(List<Satellite> maryland) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF101827),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF202A3A)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.public, size: 18, color: Color(0xFF35D39C)),
              SizedBox(width: 7),
              Text(
                'Catalog sample',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (var index = 0; index < maryland.length; index++)
            InkWell(
              onTap: () => setState(() => selectedIndex = index),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  children: [
                    Icon(
                      Icons.satellite_alt,
                      size: 16,
                      color: maryland[index].color,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        maryland[index].name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Text(
                      '${maryland[index].altitude.toStringAsFixed(0)} km',
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _infoChip(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF151F31),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildChat() {
    return Container(
      constraints: const BoxConstraints(maxHeight: 390),
      decoration: BoxDecoration(
        color: const Color(0xFF101827),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF202A3A)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.smart_toy_outlined,
                      color: Color(0xFF64D8FF),
                      size: 20,
                    ),
                    SizedBox(width: 8),
                    Text(
                      'Sky Assistant',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
                SizedBox(height: 4),
                Tooltip(
                  message:
                      'Local retrieval uses live data. Only anonymous question-topic counts are retained; chat text is never stored.',
                  child: Text(
                    'Local data retrieval · anonymous topic counts only',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                  ),
                ),
              ],
            ),
          ),
          if (assistantMemoryError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Tooltip(
                message: assistantMemoryError!,
                child: const Text(
                  'Question memory unavailable; chat still works.',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Color(0xFFFF8A8A), fontSize: 11),
                ),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                for (final prompt in assistantPrompts) _promptChip(prompt),
                _promptChip('What topics are people asking about?'),
              ],
            ),
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: ListView.builder(
                shrinkWrap: true,
                reverse: true,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: messages.length,
                itemBuilder: (_, index) {
                  final message = messages[messages.length - 1 - index];
                  final isUser = message['role'] == 'user';
                  return Align(
                    alignment: isUser
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      constraints: const BoxConstraints(maxWidth: 620),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: isUser
                            ? const Color(0xFF246B8E)
                            : const Color(0xFF151F31),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        message['text']!,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('assistant-chat-input'),
                    controller: chatController,
                    onSubmitted: (_) => sendMessage(),
                    decoration: InputDecoration(
                      hintText: 'Ask about the satellite dashboard...',
                      isDense: true,
                      filled: true,
                      fillColor: const Color(0xFF151F31),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: Color(0xFF26364D)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: Color(0xFF26364D)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: chatResponding ? null : sendMessage,
                  style: IconButton.styleFrom(
                    backgroundColor: const Color(0xFF64D8FF),
                    foregroundColor: const Color(0xFF07111D),
                  ),
                  icon: chatResponding
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _promptChip(String text) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ActionChip(
        label: Text(text, style: const TextStyle(fontSize: 11)),
        backgroundColor: const Color(0xFF151F31),
        side: const BorderSide(color: Color(0xFF26364D)),
        onPressed: () => sendMessage(text),
      ),
    );
  }

  Widget _buildMobileNav() {
    return Container(
      height: 66,
      decoration: const BoxDecoration(
        color: Color(0xFF101827),
        border: Border(top: BorderSide(color: Color(0xFF202A3A))),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _mobileNavItem(Icons.grid_view_rounded, 'Overview', 0),
          _mobileNavItem(Icons.public, 'Globe', 1),
          _mobileNavItem(Icons.satellite_alt, 'Satellites', 2),
          _mobileNavItem(Icons.public, 'World', 3),
          _mobileNavItem(Icons.chat_bubble_outline, 'Assistant', 4),
          _mobileNavItem(Icons.cloud_outlined, 'Weather', 5),
          _mobileNavItem(Icons.radar, 'Intel', 6),
        ],
      ),
    );
  }

  Widget _mobileNavItem(IconData icon, String label, int index) {
    final active = index == activePage;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => activePage = index),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 20,
              color: active ? const Color(0xFF64D8FF) : const Color(0xFF8995A8),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                color: active
                    ? const Color(0xFF64D8FF)
                    : const Color(0xFF8995A8),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class GlobePainter extends CustomPainter {
  final List<Satellite> satellites;
  final int selectedNorad;
  final double rotation;

  GlobePainter({
    required this.satellites,
    required this.selectedNorad,
    required this.rotation,
  });

  int? hitTestSatellite(Offset position, Size size) {
    var closestDistance = 18.0;
    int? closestNorad;
    for (final satellite in satellites) {
      final point = _screenPoint(_satellitePoint(satellite, size), size);
      final distance = (position - point).distance;
      if (distance <= closestDistance) {
        closestDistance = distance;
        closestNorad = satellite.norad;
      }
    }
    return closestNorad;
  }

  Offset _satellitePoint(Satellite satellite, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = min(size.width, size.height) * 0.31;
    final latitude = satellite.latitude * pi / 180;
    final longitude = satellite.longitude * pi / 180 + rotation;
    final orbitRadius =
        radius * (1.1 + (satellite.altitude / 50000).clamp(0, 0.65));
    return Offset(
      center.dx + cos(latitude) * sin(longitude) * orbitRadius,
      center.dy - sin(latitude) * orbitRadius * 0.55,
    );
  }

  Offset _screenPoint(Offset point, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final relative = point - center;
    return center +
        Offset(
          relative.dx * cos(rotation) - relative.dy * sin(rotation),
          relative.dx * sin(rotation) + relative.dy * cos(rotation),
        );
  }

  void _paintSelectedLabel(
    Canvas canvas,
    Size size,
    Offset point,
    String name,
  ) {
    final text = TextPainter(
      text: TextSpan(
        text: name,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: min(size.width * 0.42, 200));
    final width = text.width + 10;
    final height = text.height + 6;
    final left = (point.dx + 10)
        .clamp(4.0, max(4.0, size.width - width - 4))
        .toDouble();
    final top = (point.dy - height - 7)
        .clamp(4.0, max(4.0, size.height - height - 4))
        .toDouble();
    final rect = Rect.fromLTWH(left, top, width, height);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(5)),
      Paint()..color = const Color(0xE60B1120),
    );
    text.paint(canvas, Offset(left + 5, top + 3));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = min(size.width, size.height) * 0.31;

    final background = Paint()
      ..shader = const RadialGradient(
        colors: [Color(0xFF12324A), Color(0xFF090F1C)],
      ).createShader(Rect.fromCircle(center: center, radius: radius * 1.9));
    canvas.drawRect(Offset.zero & size, background);

    for (var i = 0; i < 220; i++) {
      final random = Random(i * 91);
      final x = random.nextDouble() * size.width;
      final y = random.nextDouble() * size.height;
      canvas.drawCircle(
        Offset(x, y),
        i % 11 == 0 ? 1.1 : 0.45,
        Paint()
          ..color = Colors.white.withValues(
            alpha: 0.1 + random.nextDouble() * 0.35,
          ),
      );
    }

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(rotation);
    canvas.translate(-center.dx, -center.dy);

    final earthRect = Rect.fromCircle(center: center, radius: radius);
    final earthPaint = Paint()
      ..shader = const RadialGradient(
        center: Alignment(-0.35, -0.3),
        colors: [Color(0xFF4ABBEA), Color(0xFF0D668C), Color(0xFF08263A)],
      ).createShader(earthRect);
    canvas.drawCircle(center, radius, earthPaint);

    final gridPaint = Paint()
      ..color = const Color(0xFF75CBE8).withValues(alpha: 0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (var i = -2; i <= 2; i++) {
      final y = center.dy + i * radius * 0.32;
      canvas.drawArc(
        Rect.fromCenter(
          center: Offset(center.dx, y),
          width: radius * 1.82,
          height: radius * 0.48,
        ),
        pi,
        pi,
        false,
        gridPaint,
      );
    }
    for (var i = -2; i <= 2; i++) {
      final ellipseWidth = radius * (0.22 + (2 - i.abs()) * 0.22);
      canvas.drawOval(
        Rect.fromCenter(
          center: center,
          width: ellipseWidth,
          height: radius * 2,
        ),
        gridPaint,
      );
    }

    final orbitPaint = Paint()
      ..color = const Color(0xFF64D8FF).withValues(alpha: 0.48)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawOval(
      Rect.fromCenter(
        center: center,
        width: radius * 2.35,
        height: radius * 0.95,
      ),
      orbitPaint,
    );

    for (var i = 0; i < satellites.length; i++) {
      final satellite = satellites[i];
      final isSelected = satellite.norad == selectedNorad;
      final point = _satellitePoint(satellite, size);

      canvas.drawCircle(
        point,
        isSelected ? 7 : 4,
        Paint()
          ..color = isSelected ? const Color(0xFFFFD166) : satellite.color
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
      canvas.drawCircle(
        point,
        isSelected ? 4 : 2.3,
        Paint()..color = isSelected ? const Color(0xFFFFD166) : satellite.color,
      );
      if (isSelected) _paintSelectedLabel(canvas, size, point, satellite.name);
    }

    final mdAngle = -2.2;
    final mdPoint = Offset(
      center.dx + cos(mdAngle) * radius,
      center.dy + sin(mdAngle) * radius,
    );
    canvas.drawCircle(
      mdPoint,
      5,
      Paint()
        ..color = Colors.white
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant GlobePainter oldDelegate) =>
      oldDelegate.satellites != satellites ||
      oldDelegate.selectedNorad != selectedNorad ||
      oldDelegate.rotation != rotation;
}

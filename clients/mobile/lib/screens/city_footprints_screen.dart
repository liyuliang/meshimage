import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/api_client.dart';
import '../services/media_metadata.dart';
import '../theme/ios_theme.dart';
import '../widgets/sync_error_view.dart';

class _CityPolygonFeature {
  final String name;
  final String normName;
  final double centerLng;
  final double centerLat;
  final List<List<Offset>> rings; // (lng, lat)

  const _CityPolygonFeature({
    required this.name,
    required this.normName,
    required this.centerLng,
    required this.centerLat,
    required this.rings,
  });
}

class CityFootprintsScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;
  final void Function(String cityName) onOpenCity;

  const CityFootprintsScreen({
    super.key,
    required this.api,
    required this.userId,
    required this.onOpenCity,
  });

  @override
  State<CityFootprintsScreen> createState() => _CityFootprintsScreenState();
}

class _CityFootprintsScreenState extends State<CityFootprintsScreen> {
  static List<_CityPolygonFeature>? _cachedChinaFeatures;

  String _selectedCountry = 'CN';
  FootprintsSummary? _summary;
  List<_CityPolygonFeature> _chinaFeatures = const [];
  double? _deviceLat;
  double? _deviceLng;
  String _deviceCityLabel = '';
  bool _loading = true;
  bool _mapTouchActive = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _initAndLoad();
  }

  static String _normCityName(String s) {
    var out = s.trim();
    if (out == '台湾省' || out == '台北市' || out == '台北') return '台湾';
    for (final suffix in ['特别行政区', '自治州', '地区', '盟', '市']) {
      if (out.endsWith(suffix) && out.length > suffix.length) {
        out = out.substring(0, out.length - suffix.length);
        break;
      }
    }
    return out;
  }

  Future<void> _ensureChinaMapLoaded() async {
    if (_cachedChinaFeatures != null) {
      _chinaFeatures = _cachedChinaFeatures!;
      return;
    }
    try {
      final rawStr = await rootBundle.loadString('assets/maps/china_cities.json');
      final decoded = jsonDecode(rawStr) as Map<String, dynamic>;
      final rawList = (decoded['features'] as List<dynamic>? ?? []);
      final parsed = <_CityPolygonFeature>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final name = (item['n'] ?? '').toString();
        final cList = (item['c'] as List<dynamic>? ?? [0, 0]);
        final cLng = cList.isNotEmpty ? (cList[0] as num).toDouble() : 0.0;
        final cLat = cList.length > 1 ? (cList[1] as num).toDouble() : 0.0;
        final pList = (item['p'] as List<dynamic>? ?? []);
        final rings = <List<Offset>>[];
        for (final r in pList) {
          if (r is! List) continue;
          final pts = <Offset>[];
          for (final pt in r) {
            if (pt is List && pt.length >= 2) {
              pts.add(Offset((pt[0] as num).toDouble(), (pt[1] as num).toDouble()));
            }
          }
          if (pts.length >= 3) rings.add(pts);
        }
        if (name.isNotEmpty && rings.isNotEmpty) {
          parsed.add(_CityPolygonFeature(
            name: name,
            normName: _normCityName(name),
            centerLng: cLng,
            centerLat: cLat,
            rings: rings,
          ));
        }
      }
      _cachedChinaFeatures = parsed;
      _chinaFeatures = parsed;
    } catch (_) {
      _chinaFeatures = const [];
    }
  }

  static const String _deviceCityCacheKey = 'footprints_device_city_v1';

  String _summaryCacheKey(String country) => 'footprints_summary_v1_${widget.userId}_$country';

  Future<void> _detectDeviceCity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedRaw = prefs.getString(_deviceCityCacheKey);
      if (cachedRaw != null && cachedRaw.isNotEmpty) {
        final decoded = jsonDecode(cachedRaw);
        if (decoded is Map<String, dynamic>) {
          final lat = (decoded['lat'] as num?)?.toDouble();
          final lng = (decoded['lng'] as num?)?.toDouble();
          final label = (decoded['label'] ?? '').toString();
          if (lat != null && lng != null && mounted && _deviceLat == null) {
            setState(() {
              _deviceLat = lat;
              _deviceLng = lng;
              _deviceCityLabel = label;
            });
          }
        }
      }
    } catch (_) {}

    try {
      final perm = await PhotoManager.getPermissionState(
        requestOption: const PermissionRequestOption(
          androidPermission: AndroidPermission(type: RequestType.image, mediaLocation: true),
        ),
      );
      if (!perm.hasAccess) return;
      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.image,
        onlyAll: true,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      if (paths.isEmpty) return;
      final recent = await paths.first.getAssetListPaged(page: 0, size: 12);
      for (final asset in recent) {
        final ll = await asset.latlngAsync();
        final lat = ll?.latitude;
        final lng = ll?.longitude;
        if (lat != null && lng != null && (lat.abs() > 0.01 || lng.abs() > 0.01)) {
          final loc = lookupOfflineCityLocation(lat, lng);
          final clean = loc.replaceAll(RegExp(r'\s*\([^)]*\)$'), '').trim();
          final city = clean.contains('·') ? clean.split('·').last.trim() : clean;
          final label = city.contains('°') ? '' : city;
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString(
              _deviceCityCacheKey,
              jsonEncode({'lat': lat, 'lng': lng, 'label': label}),
            );
          } catch (_) {}
          if (!mounted) return;
          setState(() {
            _deviceLat = lat;
            _deviceLng = lng;
            _deviceCityLabel = label;
          });
          return;
        }
      }
    } catch (_) {}
  }

  Future<void> _initAndLoad() async {
    await Future.wait([
      _ensureChinaMapLoaded(),
      _detectDeviceCity(),
      _load(),
    ]);
  }

  Future<void> _load([String? country]) async {
    final target = country ?? _selectedCountry;
    String? cachedRaw;
    FootprintsSummary? cachedSummary;
    try {
      final prefs = await SharedPreferences.getInstance();
      cachedRaw = prefs.getString(_summaryCacheKey(target));
      if (cachedRaw != null && cachedRaw.isNotEmpty) {
        final decoded = jsonDecode(cachedRaw);
        if (decoded is Map<String, dynamic>) {
          cachedSummary = FootprintsSummary.fromJson(decoded);
        }
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _selectedCountry = target;
      _error = null;
      if (cachedSummary != null) {
        _summary = cachedSummary;
        _loading = false;
      } else {
        _loading = true;
      }
    });

    try {
      final res = await widget.api.getCityFootprints(userId: widget.userId, country: target);
      final encoded = jsonEncode(res.toJson());
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_summaryCacheKey(target), encoded);
      } catch (_) {}
      if (!mounted) return;
      if (_selectedCountry == target && (encoded != cachedRaw || _summary == null)) {
        setState(() => _summary = res);
      }
    } catch (e) {
      if (mounted && _summary == null) {
        setState(() => _error = e);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static Color _heatColor(int level) {
    switch (level) {
      case 1:
        return const Color(0xFF93C5FD);
      case 2:
        return const Color(0xFF3B82F6);
      case 3:
        return const Color(0xFF1D4ED8);
      case 4:
        return const Color(0xFF1E3A8A);
      default:
        return IOSTheme.isDark ? const Color(0xFF1F2633) : const Color(0xFFE8EEF5);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    final maxCount = (summary?.cities.isNotEmpty == true)
        ? summary!.cities.map((e) => e.count).reduce(math.max)
        : 1;

    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        middle: Text(IOSTheme.tr('城市足迹', 'City Footprints'), style: TextStyle(color: IOSTheme.textPrimary)),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          minSize: 28,
          onPressed: _loading ? null : () => _load(),
          child: const Icon(CupertinoIcons.refresh, size: 20),
        ),
      ),
      child: SafeArea(
        child: _loading && summary == null
            ? const Center(child: CupertinoActivityIndicator())
            : summary == null && _error != null
                ? SyncErrorStateCard(
                    error: _error!,
                    onRetry: () => _load(),
                    onRelogin: widget.api.onUnauthorized,
                  )
                : CustomScrollView(
                    physics: _mapTouchActive
                        ? const NeverScrollableScrollPhysics()
                        : const BouncingScrollPhysics(),
                    slivers: [
                      if (summary != null) ...[
                        // Country selector
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: 46,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
                              itemCount: summary.countries.length,
                              separatorBuilder: (_, __) => const SizedBox(width: 8),
                              itemBuilder: (_, idx) {
                                final c = summary.countries[idx];
                                final active = c.code == _selectedCountry;
                                return GestureDetector(
                                  onTap: () => _load(c.code),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: active ? IOSTheme.accentBlue : IOSTheme.bgPanel,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: active ? IOSTheme.accentBlue : IOSTheme.border,
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Text(
                                      '${c.name} ${c.visitedCities > 0 ? '(${c.visitedCities})' : ''}'.trim(),
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: active ? CupertinoColors.white : IOSTheme.textPrimary,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        // Summary card
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                            child: IOSTheme.card(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        '${summary.countryName} · ${summary.visitedCities}/${summary.totalCities}',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                          color: IOSTheme.textPrimary,
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: IOSTheme.accentBlue.withOpacity(0.14),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          '${summary.visitedPct.toStringAsFixed(1)}%',
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: IOSTheme.accentBlue,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      height: 7,
                                      color: IOSTheme.bgBase,
                                      child: FractionallySizedBox(
                                        alignment: Alignment.centerLeft,
                                        widthFactor: (summary.visitedPct / 100).clamp(0.0, 1.0),
                                        child: Container(
                                          decoration: const BoxDecoration(
                                            gradient: LinearGradient(
                                              colors: [Color(0xFF60A5FA), Color(0xFF1D4ED8)],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    IOSTheme.tr(
                                      '${summary.totalPhotos} 张照片${_deviceCityLabel.isNotEmpty ? ' · 当前 $_deviceCityLabel' : ''}',
                                      '${summary.totalPhotos} photos${_deviceCityLabel.isNotEmpty ? ' · $_deviceCityLabel' : ''}',
                                    ),
                                    style: TextStyle(fontSize: 11, color: IOSTheme.textDim),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // Offline vector city-block map
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                            child: IOSTheme.card(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  SizedBox(
                                    height: 290,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        color: IOSTheme.bgBase,
                                        child: _FootprintMapCanvas(
                                          summary: summary,
                                          chinaFeatures: _chinaFeatures,
                                          focusLat: _deviceLat,
                                          focusLng: _deviceLng,
                                          onTouchActiveChanged: (active) {
                                            if (_mapTouchActive != active && mounted) {
                                              setState(() => _mapTouchActive = active);
                                            }
                                          },
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Text(IOSTheme.tr('少', 'Less'), style: TextStyle(fontSize: 10, color: IOSTheme.textFaint)),
                                      const SizedBox(width: 4),
                                      for (final lv in [0, 1, 2, 3, 4])
                                        Container(
                                          width: 12,
                                          height: 12,
                                          margin: const EdgeInsets.symmetric(horizontal: 2),
                                          decoration: BoxDecoration(
                                            color: _heatColor(lv),
                                            borderRadius: BorderRadius.circular(3),
                                            border: Border.all(color: IOSTheme.border, width: 0.4),
                                          ),
                                        ),
                                      const SizedBox(width: 4),
                                      Text(IOSTheme.tr('多', 'More'), style: TextStyle(fontSize: 10, color: IOSTheme.textFaint)),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // Visited city ranking list
                        if (summary.cities.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: Center(
                                child: Text(
                                  IOSTheme.tr('暂无足迹', 'No footprints'),
                                  style: TextStyle(color: IOSTheme.textDim, fontSize: 13),
                                ),
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
                            sliver: SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (ctx, idx) {
                                  final c = summary.cities[idx];
                                  final ratio = maxCount > 0 ? (c.count / maxCount).clamp(0.08, 1.0) : 0.1;
                                  return GestureDetector(
                                    onTap: () => widget.onOpenCity(c.city),
                                    child: Container(
                                      margin: const EdgeInsets.only(bottom: 8),
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      decoration: BoxDecoration(
                                        color: IOSTheme.bgPanel,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(color: IOSTheme.border, width: 0.7),
                                      ),
                                      child: Row(
                                        children: [
                                          Container(
                                            width: 12,
                                            height: 12,
                                            decoration: BoxDecoration(
                                              color: _heatColor(c.level),
                                              borderRadius: BorderRadius.circular(3),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          SizedBox(
                                            width: 78,
                                            child: Text(
                                              c.city,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: IOSTheme.textPrimary,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: ClipRRect(
                                              borderRadius: BorderRadius.circular(4),
                                              child: Container(
                                                height: 7,
                                                color: IOSTheme.bgBase,
                                                child: FractionallySizedBox(
                                                  alignment: Alignment.centerLeft,
                                                  widthFactor: ratio,
                                                  child: Container(color: _heatColor(c.level)),
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Text(
                                            '${c.count}',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: IOSTheme.textPrimary,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Icon(CupertinoIcons.chevron_right, size: 13, color: IOSTheme.textFaint),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                                childCount: summary.cities.length,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
      ),
    );
  }
}

class _FootprintMapCanvas extends StatefulWidget {
  final FootprintsSummary summary;
  final List<_CityPolygonFeature> chinaFeatures;
  final double? focusLat;
  final double? focusLng;
  final ValueChanged<bool>? onTouchActiveChanged;

  const _FootprintMapCanvas({
    required this.summary,
    required this.chinaFeatures,
    this.focusLat,
    this.focusLng,
    this.onTouchActiveChanged,
  });

  @override
  State<_FootprintMapCanvas> createState() => _FootprintMapCanvasState();
}

class _FootprintMapCanvasState extends State<_FootprintMapCanvas> {
  static const double _rasterScale = 3.5;
  static const double _defaultFocusScale = 4.0;

  final TransformationController _transformCtrl = TransformationController();
  final Set<int> _activePointers = <int>{};
  bool _suppressTransformNotify = false;
  Size? _cachedSize;
  String? _cachedCountry;
  bool? _cachedDark;
  FootprintsSummary? _cachedSummary;
  double? _cachedFocusLat;
  double? _cachedFocusLng;
  bool _initialTransformApplied = false;

  final Map<int, ui.Image> _tierImages = {};
  final Set<int> _rasterizingTiers = {};
  int _activeTier = 2;

  @override
  void initState() {
    super.initState();
    _transformCtrl.addListener(_onTransformChanged);
  }

  @override
  void dispose() {
    _transformCtrl.removeListener(_onTransformChanged);
    _transformCtrl.dispose();
    _clearImages();
    super.dispose();
  }

  void _clearImages() {
    for (final img in _tierImages.values) {
      img.dispose();
    }
    _tierImages.clear();
    _rasterizingTiers.clear();
  }

  int _tierForScale(double scale) {
    if (scale >= 2.8) return 0; // Local focus around current city
    if (scale >= 1.6) return 1; // Regional expansion
    return 2; // Full country / global
  }

  void _onTransformChanged() {
    if (_suppressTransformNotify) return;
    final nextTier = _tierForScale(_transformCtrl.value.getMaxScaleOnAxis());
    if (nextTier != _activeTier && mounted) {
      setState(() => _activeTier = nextTier);
    }
  }

  (double, double) _resolvedFocusCoords() {
    if (widget.summary.country == 'CN') {
      if (widget.focusLat != null &&
          widget.focusLng != null &&
          widget.focusLat! >= 17.0 &&
          widget.focusLat! <= 55.0 &&
          widget.focusLng! >= 72.0 &&
          widget.focusLng! <= 136.0) {
        return (widget.focusLat!, widget.focusLng!);
      }
      if (widget.summary.cities.isNotEmpty) {
        final top = widget.summary.cities.first;
        if (top.lat != 0 || top.lng != 0) return (top.lat, top.lng);
      }
      return (39.9042, 116.4074); // Beijing fallback
    }
    if (widget.summary.cities.isNotEmpty) {
      final top = widget.summary.cities.first;
      if (top.lat != 0 || top.lng != 0) return (top.lat, top.lng);
    }
    if (widget.summary.baseline.isNotEmpty) {
      final first = widget.summary.baseline.first;
      if (first.lat != 0 || first.lng != 0) return (first.lat, first.lng);
    }
    return (35.0, 105.0);
  }

  void _applyFocusMatrix(Size size, (double, double, double, double) b, {double scale = _defaultFocusScale}) {
    final focus = _resolvedFocusCoords();
    final p = _project(focus.$1, focus.$2, size, b);
    var tx = size.width / 2 - p.dx * scale;
    var ty = size.height / 2 - p.dy * scale;
    tx = tx.clamp(-size.width * (scale - 1.0), 0.0);
    ty = ty.clamp(-size.height * (scale - 1.0), 0.0);
    _suppressTransformNotify = true;
    _transformCtrl.value = Matrix4.identity()
      ..translate(tx, ty)
      ..scale(scale);
    _activeTier = _tierForScale(scale);
    _suppressTransformNotify = false;
  }

  (double minLat, double maxLat, double minLng, double maxLng) _bounds() {
    if (widget.summary.country == 'CN') {
      return (17.8, 54.0, 73.2, 135.5);
    }
    final pts = widget.summary.baseline.isNotEmpty ? widget.summary.baseline : widget.summary.cities;
    if (pts.isEmpty) {
      return (-50.0, 65.0, -140.0, 165.0);
    }
    var minLat = 90.0, maxLat = -90.0, minLng = 180.0, maxLng = -180.0;
    for (final p in pts) {
      if (p.lat == 0 && p.lng == 0) continue;
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lng < minLng) minLng = p.lng;
      if (p.lng > maxLng) maxLng = p.lng;
    }
    if (maxLat <= minLat) {
      minLat -= 5;
      maxLat += 5;
    }
    if (maxLng <= minLng) {
      minLng -= 5;
      maxLng += 5;
    }
    final padLat = (maxLat - minLat) * 0.22;
    final padLng = (maxLng - minLng) * 0.22;
    return (minLat - padLat, maxLat + padLat, minLng - padLng, maxLng + padLng);
  }

  Offset _project(double lat, double lng, Size size, (double, double, double, double) b) {
    const pad = 10.0;
    final midLatRad = ((b.$1 + b.$2) / 2.0) * math.pi / 180.0;
    final cosLat = math.cos(midLatRad).clamp(0.35, 1.0);
    final dataW = math.max(0.01, (b.$4 - b.$3) * cosLat);
    final dataH = math.max(0.01, b.$2 - b.$1);

    final availW = math.max(1.0, size.width - pad * 2);
    final availH = math.max(1.0, size.height - pad * 2);
    final scale = math.min(availW / dataW, availH / dataH);

    final drawnW = dataW * scale;
    final drawnH = dataH * scale;
    final offsetX = pad + (availW - drawnW) / 2.0;
    final offsetY = pad + (availH - drawnH) / 2.0;

    final x = offsetX + (lng - b.$3) * cosLat * scale;
    final y = offsetY + (b.$2 - lat) * scale;
    return Offset(x, y);
  }

  Map<String, CityFootprint> _visitedLookup() {
    final map = <String, CityFootprint>{};
    for (final c in widget.summary.cities) {
      map[_CityFootprintsScreenState._normCityName(c.city)] = c;
    }
    return map;
  }

  bool _inTierRange(double lat, double lng, (double, double) focus, int tier) {
    if (tier >= 2) return true;
    final maxDeg = tier == 0 ? 5.5 : 13.5;
    return (lat - focus.$1).abs() <= maxDeg && (lng - focus.$2).abs() <= maxDeg * 1.25;
  }

  void _ensureTierRasterized(
    int tier,
    Size size,
    (double, double, double, double) b,
    Map<String, CityFootprint> visitedMap,
  ) {
    final isDark = IOSTheme.isDark;
    final contextChanged = _cachedSize != size ||
        _cachedCountry != widget.summary.country ||
        _cachedDark != isDark ||
        _cachedSummary != widget.summary ||
        _cachedFocusLat != widget.focusLat ||
        _cachedFocusLng != widget.focusLng;

    if (contextChanged) {
      final countryChanged = _cachedCountry != widget.summary.country;
      _cachedSize = size;
      _cachedCountry = widget.summary.country;
      _cachedDark = isDark;
      _cachedSummary = widget.summary;
      _cachedFocusLat = widget.focusLat;
      _cachedFocusLng = widget.focusLng;
      _clearImages();
      if (!_initialTransformApplied || countryChanged) {
        _initialTransformApplied = true;
        _suppressTransformNotify = true;
        _transformCtrl.value = Matrix4.identity();
        _activeTier = 2;
        _suppressTransformNotify = false;
        tier = _activeTier;
      }
    }

    if (_tierImages.containsKey(tier) || _rasterizingTiers.contains(tier)) {
      return;
    }
    _rasterizingTiers.add(tier);

    final focus = _resolvedFocusCoords();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(_rasterScale, _rasterScale);

    if (widget.summary.country == 'CN' && widget.chinaFeatures.isNotEmpty) {
      final unvisitedFill = Paint()
        ..color = _CityFootprintsScreenState._heatColor(0)
        ..style = PaintingStyle.fill;
      final unvisitedStroke = Paint()
        ..color = isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.55;

      final visitedItems = <(CityFootprint, Path)>[];
      for (final f in widget.chinaFeatures) {
        if (!_inTierRange(f.centerLat, f.centerLng, focus, tier)) continue;
        final path = Path();
        for (final ring in f.rings) {
          for (var i = 0; i < ring.length; i++) {
            final p = _project(ring[i].dy, ring[i].dx, size, b);
            if (i == 0) {
              path.moveTo(p.dx, p.dy);
            } else {
              path.lineTo(p.dx, p.dy);
            }
          }
          path.close();
        }
        final hit = visitedMap[f.normName];
        if (hit != null) {
          visitedItems.add((hit, path));
        } else {
          canvas.drawPath(path, unvisitedFill);
          canvas.drawPath(path, unvisitedStroke);
        }
      }

      visitedItems.sort((a, b) => a.$1.count.compareTo(b.$1.count));
      for (final item in visitedItems) {
        final c = item.$1;
        final path = item.$2;
        canvas.drawPath(
          path,
          Paint()
            ..color = _CityFootprintsScreenState._heatColor(c.level)
            ..style = PaintingStyle.fill,
        );
        canvas.drawPath(
          path,
          Paint()
            ..color = CupertinoColors.white.withOpacity(0.85)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.85,
        );
      }
    } else {
      for (final c in widget.summary.baseline) {
        if (c.count > 0 || (c.lat == 0 && c.lng == 0)) continue;
        if (!_inTierRange(c.lat, c.lng, focus, tier)) continue;
        final p = _project(c.lat, c.lng, size, b);
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromCenter(center: p, width: 9, height: 9), const Radius.circular(2.5)),
          Paint()..color = _CityFootprintsScreenState._heatColor(0),
        );
      }

      final visited = List<CityFootprint>.from(widget.summary.cities)..sort((a, b) => a.count.compareTo(b.count));
      for (final c in visited) {
        if (c.lat == 0 && c.lng == 0) continue;
        if (!_inTierRange(c.lat, c.lng, focus, tier)) continue;
        final p = _project(c.lat, c.lng, size, b);
        final color = _CityFootprintsScreenState._heatColor(c.level);
        final side = 16.0 + c.level * 4.0;
        final rect = RRect.fromRectAndRadius(
          Rect.fromCenter(center: p, width: side, height: side),
          const Radius.circular(4),
        );
        canvas.drawRRect(rect, Paint()..color = color);
        canvas.drawRRect(
          rect,
          Paint()
            ..color = CupertinoColors.white.withOpacity(0.8)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.9,
        );
      }
    }

    final pic = recorder.endRecording();
    final pxW = math.max(1, (size.width * _rasterScale).round());
    final pxH = math.max(1, (size.height * _rasterScale).round());
    final targetTier = tier;
    pic.toImage(pxW, pxH).then((img) {
      pic.dispose();
      _rasterizingTiers.remove(targetTier);
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() {
        _tierImages[targetTier]?.dispose();
        _tierImages[targetTier] = img;
      });
    }).catchError((_) {
      pic.dispose();
      _rasterizingTiers.remove(targetTier);
    });
  }

  ui.Image? _bestAvailableImage(int desiredTier) {
    if (_tierImages.containsKey(desiredTier)) return _tierImages[desiredTier];
    if (_tierImages.containsKey(2)) return _tierImages[2];
    if (_tierImages.containsKey(1)) return _tierImages[1];
    if (_tierImages.containsKey(0)) return _tierImages[0];
    return null;
  }

  void _handlePointerDown(PointerDownEvent e) {
    final wasEmpty = _activePointers.isEmpty;
    _activePointers.add(e.pointer);
    if (wasEmpty) {
      widget.onTouchActiveChanged?.call(true);
    }
  }

  void _handlePointerEnd(int pointer) {
    if (_activePointers.remove(pointer) && _activePointers.isEmpty) {
      widget.onTouchActiveChanged?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visitedMap = _visitedLookup();
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final b = _bounds();
        _ensureTierRasterized(_activeTier, size, b, visitedMap);
        final img = _bestAvailableImage(_activeTier);
        return Stack(
          children: [
            Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _handlePointerDown,
              onPointerUp: (e) => _handlePointerEnd(e.pointer),
              onPointerCancel: (e) => _handlePointerEnd(e.pointer),
              child: RepaintBoundary(
                child: InteractiveViewer(
                  transformationController: _transformCtrl,
                  minScale: 1.0,
                  maxScale: 8.0,
                  panEnabled: true,
                  scaleEnabled: true,
                  panAxis: PanAxis.free,
                  child: img == null
                      ? const Center(child: CupertinoActivityIndicator())
                      : CustomPaint(
                          size: size,
                          painter: _FootprintImagePainter(image: img),
                        ),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    onTap: () => setState(() => _applyFocusMatrix(size, b, scale: _defaultFocusScale)),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: IOSTheme.bgPanel.withOpacity(0.9),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: IOSTheme.border, width: 0.6),
                      ),
                      child: Text(
                        IOSTheme.tr('当前', 'Here'),
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => setState(() {
                      _transformCtrl.value = Matrix4.identity();
                      _activeTier = 2;
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: IOSTheme.bgPanel.withOpacity(0.9),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: IOSTheme.border, width: 0.6),
                      ),
                      child: Text(
                        IOSTheme.tr('全览', 'All'),
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FootprintImagePainter extends CustomPainter {
  final ui.Image image;

  const _FootprintImagePainter({required this.image});

  @override
  void paint(Canvas canvas, Size size) {
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final dst = Offset.zero & size;
    canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(covariant _FootprintImagePainter oldDelegate) {
    return oldDelegate.image != image;
  }
}

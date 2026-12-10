import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import '../services/api_client.dart';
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
  bool _loading = true;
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

  Future<void> _initAndLoad() async {
    await _ensureChinaMapLoaded();
    await _load();
  }

  Future<void> _load([String? country]) async {
    final target = country ?? _selectedCountry;
    setState(() {
      _selectedCountry = target;
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.api.getCityFootprints(userId: widget.userId, country: target);
      if (!mounted) return;
      setState(() => _summary = res);
    } catch (e) {
      if (mounted) setState(() => _error = e);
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
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    slivers: [
                      CupertinoSliverRefreshControl(onRefresh: () => _load()),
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
                                    IOSTheme.tr('${summary.totalPhotos} 张照片 · 双指缩放查看城市块', '${summary.totalPhotos} photos · Pinch to zoom'),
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
                                          onTapCity: widget.onOpenCity,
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
  final void Function(String cityName) onTapCity;

  const _FootprintMapCanvas({
    required this.summary,
    required this.chinaFeatures,
    required this.onTapCity,
  });

  @override
  State<_FootprintMapCanvas> createState() => _FootprintMapCanvasState();
}

class _FootprintMapCanvasState extends State<_FootprintMapCanvas> {
  Size? _cachedSize;
  String? _cachedCountry;
  bool? _cachedDark;
  FootprintsSummary? _cachedSummary;
  List<(_CityPolygonFeature, Path, Offset)> _builtChina = const [];
  ui.Picture? _bgPicture;

  @override
  void dispose() {
    _bgPicture?.dispose();
    super.dispose();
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

  void _ensureBuiltAndCached(Size size, (double, double, double, double) b, Map<String, CityFootprint> visitedMap) {
    final isDark = IOSTheme.isDark;
    if (_cachedSize == size &&
        _cachedCountry == widget.summary.country &&
        _cachedDark == isDark &&
        _cachedSummary == widget.summary &&
        _bgPicture != null) {
      return;
    }
    _cachedSize = size;
    _cachedCountry = widget.summary.country;
    _cachedDark = isDark;
    _cachedSummary = widget.summary;
    _bgPicture?.dispose();
    _bgPicture = null;

    if (widget.summary.country != 'CN' || widget.chinaFeatures.isEmpty) {
      _builtChina = const [];
      return;
    }

    final built = <(_CityPolygonFeature, Path, Offset)>[];
    for (final f in widget.chinaFeatures) {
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
      final centerPt = _project(f.centerLat, f.centerLng, size, b);
      built.add((f, path, centerPt));
    }
    _builtChina = built;

    // Pre-record all 370 city blocks + visited heat fills into a single GPU Picture
    // so InteractiveViewer pan/zoom replays in 1 drawPicture call (< 0.1ms).
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final unvisitedFill = Paint()
      ..color = _CityFootprintsScreenState._heatColor(0)
      ..style = PaintingStyle.fill;
    final unvisitedStroke = Paint()
      ..color = isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.55;

    final visitedItems = <(_CityPolygonFeature, CityFootprint, Path, Offset)>[];
    for (final item in built) {
      final f = item.$1;
      final path = item.$2;
      final hit = visitedMap[f.normName];
      if (hit != null) {
        visitedItems.add((f, hit, path, item.$3));
      } else {
        canvas.drawPath(path, unvisitedFill);
        canvas.drawPath(path, unvisitedStroke);
      }
    }

    visitedItems.sort((a, b) => a.$2.count.compareTo(b.$2.count));
    for (final item in visitedItems) {
      final f = item.$1;
      final c = item.$2;
      final path = item.$3;
      final p = item.$4;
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
          ..strokeWidth = 0.9,
      );

      final tp = TextPainter(
        text: TextSpan(
          text: '${f.normName} ${c.count}',
          style: TextStyle(
            fontSize: 8.5,
            fontWeight: FontWeight.w700,
            color: IOSTheme.textPrimary,
            shadows: [
              Shadow(color: IOSTheme.bgBase.withOpacity(0.9), blurRadius: 3),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(p.dx - tp.width / 2, p.dy - tp.height / 2));
    }
    _bgPicture = recorder.endRecording();
  }

  @override
  Widget build(BuildContext context) {
    final useChinaPolys = widget.summary.country == 'CN' && widget.chinaFeatures.isNotEmpty;
    final visitedMap = _visitedLookup();

    return LayoutBuilder(
      builder: (ctx, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final b = _bounds();
        _ensureBuiltAndCached(size, b, visitedMap);
        return InteractiveViewer(
          minScale: 1.0,
          maxScale: 12.0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              if (useChinaPolys) {
                for (final item in _builtChina) {
                  final hit = visitedMap[item.$1.normName];
                  if (hit != null && item.$2.contains(details.localPosition)) {
                    widget.onTapCity(hit.city);
                    return;
                  }
                }
              }
              CityFootprint? best;
              var bestDist = 26.0;
              for (final c in widget.summary.cities) {
                if (c.lat == 0 && c.lng == 0) continue;
                final pos = _project(c.lat, c.lng, size, b);
                final d = (pos - details.localPosition).distance;
                if (d <= bestDist) {
                  bestDist = d;
                  best = c;
                }
              }
              if (best != null) {
                widget.onTapCity(best.city);
              }
            },
            child: CustomPaint(
              size: size,
              painter: _FootprintMapPainter(
                summary: widget.summary,
                cachedPicture: _bgPicture,
                project: (lat, lng) => _project(lat, lng, size, b),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FootprintMapPainter extends CustomPainter {
  final FootprintsSummary summary;
  final ui.Picture? cachedPicture;
  final Offset Function(double lat, double lng) project;

  _FootprintMapPainter({
    required this.summary,
    required this.cachedPicture,
    required this.project,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (cachedPicture != null) {
      canvas.drawPicture(cachedPicture!);
      return;
    }

    // Non-China / Global fallback: render rounded city blocks (squares, not dots)
    final gridPaint = Paint()
      ..color = IOSTheme.border.withOpacity(0.3)
      ..strokeWidth = 0.6;
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(Offset(size.width * i / 4, 0), Offset(size.width * i / 4, size.height), gridPaint);
      canvas.drawLine(Offset(0, size.height * i / 4), Offset(size.width, size.height * i / 4), gridPaint);
    }

    for (final c in summary.baseline) {
      if (c.count > 0 || (c.lat == 0 && c.lng == 0)) continue;
      final p = project(c.lat, c.lng);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: p, width: 8, height: 8), const Radius.circular(2)),
        Paint()..color = _CityFootprintsScreenState._heatColor(0),
      );
    }

    final visited = List<CityFootprint>.from(summary.cities)..sort((a, b) => a.count.compareTo(b.count));
    for (final c in visited) {
      if (c.lat == 0 && c.lng == 0) continue;
      final p = project(c.lat, c.lng);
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
          ..strokeWidth = 1.0,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: '${_CityFootprintsScreenState._normCityName(c.city)} ${c.count}',
          style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(p.dx - tp.width / 2, p.dy + side / 2 + 2));
    }
  }

  @override
  bool shouldRepaint(covariant _FootprintMapPainter oldDelegate) {
    return oldDelegate.summary != summary || oldDelegate.cachedPicture != cachedPicture;
  }
}

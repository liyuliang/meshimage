import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../theme/ios_theme.dart';
import '../widgets/sync_error_view.dart';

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
  String _selectedCountry = 'CN';
  FootprintsSummary? _summary;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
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
        return const Color(0xFF7DD3FC);
      case 2:
        return const Color(0xFF3B82F6);
      case 3:
        return const Color(0xFF1D4ED8);
      case 4:
        return const Color(0xFF1E3A8A);
      default:
        return const Color(0x448E96A8);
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
                                    IOSTheme.tr('${summary.totalPhotos} 张照片', '${summary.totalPhotos} photos'),
                                    style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // Offline vector footprint map
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                            child: IOSTheme.card(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  SizedBox(
                                    height: 250,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        color: IOSTheme.bgBase,
                                        child: _FootprintMapCanvas(
                                          summary: summary,
                                          onTapCity: (city) => widget.onOpenCity(city.city),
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

class _FootprintMapCanvas extends StatelessWidget {
  final FootprintsSummary summary;
  final ValueChanged<CityFootprint> onTapCity;

  const _FootprintMapCanvas({
    required this.summary,
    required this.onTapCity,
  });

  // Simplified China mainland + Hainan + Taiwan outline in (lat, lng).
  static const List<(double, double)> _chinaOutline = [
    (53.5, 123.5), (51.5, 126.9), (48.4, 134.8), (45.1, 133.2), (42.8, 130.6),
    (40.0, 124.2), (38.9, 121.6), (39.9, 119.5), (38.0, 117.9), (37.5, 122.1),
    (35.0, 119.2), (32.0, 121.9), (30.2, 121.6), (27.9, 121.0), (24.5, 118.2),
    (22.5, 114.2), (20.9, 110.1), (21.5, 108.0), (22.8, 106.7), (21.2, 101.6),
    (24.0, 97.9), (28.1, 96.5), (27.8, 92.0), (28.3, 86.0), (32.0, 78.6),
    (36.9, 75.0), (41.2, 79.0), (45.2, 82.5), (49.1, 87.3), (47.2, 90.8),
    (43.2, 96.2), (42.4, 105.0), (45.0, 111.8), (49.8, 117.5), (53.5, 123.5),
  ];

  (double minLat, double maxLat, double minLng, double maxLng) _bounds() {
    if (summary.country == 'CN') {
      return (17.5, 54.5, 73.0, 136.0);
    }
    final pts = summary.baseline.isNotEmpty ? summary.baseline : summary.cities;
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
    final padLat = (maxLat - minLat) * 0.18;
    final padLng = (maxLng - minLng) * 0.18;
    return (minLat - padLat, maxLat + padLat, minLng - padLng, maxLng + padLng);
  }

  Offset _project(double lat, double lng, Size size, (double, double, double, double) b) {
    const pad = 16.0;
    final w = math.max(1.0, size.width - pad * 2);
    final h = math.max(1.0, size.height - pad * 2);
    final x = pad + ((lng - b.$3) / math.max(0.01, b.$4 - b.$3)) * w;
    final y = pad + (1.0 - (lat - b.$1) / math.max(0.01, b.$2 - b.$1)) * h;
    return Offset(x, y);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final b = _bounds();
        return InteractiveViewer(
          minScale: 1.0,
          maxScale: 4.5,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              CityFootprint? best;
              var bestDist = 26.0;
              for (final c in summary.cities) {
                if (c.lat == 0 && c.lng == 0) continue;
                final pos = _project(c.lat, c.lng, size, b);
                final d = (pos - details.localPosition).distance;
                if (d <= bestDist) {
                  bestDist = d;
                  best = c;
                }
              }
              if (best != null) {
                onTapCity(best);
              }
            },
            child: CustomPaint(
              size: size,
              painter: _FootprintMapPainter(
                summary: summary,
                bounds: b,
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
  final (double, double, double, double) bounds;
  final Offset Function(double lat, double lng) project;

  _FootprintMapPainter({
    required this.summary,
    required this.bounds,
    required this.project,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle graticule
    final gridPaint = Paint()
      ..color = IOSTheme.border.withOpacity(0.35)
      ..strokeWidth = 0.6;
    for (var i = 1; i < 4; i++) {
      final x = size.width * i / 4;
      final y = size.height * i / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    if (summary.country == 'CN') {
      final path = Path();
      for (var i = 0; i < _FootprintMapCanvas._chinaOutline.length; i++) {
        final pt = _FootprintMapCanvas._chinaOutline[i];
        final p = project(pt.$1, pt.$2);
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = IOSTheme.bgPanel
          ..style = PaintingStyle.fill,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = IOSTheme.borderStrong
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1,
      );
    }

    // Unvisited baseline city dots
    final unvisitedPaint = Paint()..color = const Color(0x448E96A8);
    for (final c in summary.baseline) {
      if (c.count > 0 || (c.lat == 0 && c.lng == 0)) continue;
      final p = project(c.lat, c.lng);
      canvas.drawCircle(p, 2.5, unvisitedPaint);
    }

    // Visited cities sorted ascending so highest counts paint on top
    final visited = List<CityFootprint>.from(summary.cities)..sort((a, b) => a.count.compareTo(b.count));
    for (final c in visited) {
      if (c.lat == 0 && c.lng == 0) continue;
      final p = project(c.lat, c.lng);
      final color = _CityFootprintsScreenState._heatColor(c.level);
      final radius = 6.5 + (c.level * 2.5);

      // Soft heat halo
      canvas.drawCircle(
        p,
        radius + 4,
        Paint()..color = color.withOpacity(0.24),
      );
      // City block / circle
      canvas.drawCircle(p, radius, Paint()..color = color);
      canvas.drawCircle(
        p,
        radius,
        Paint()
          ..color = CupertinoColors.white.withOpacity(0.7)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );

      final tp = TextPainter(
        text: TextSpan(
          text: '${c.city.replaceAll('市', '')} ${c.count}',
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: IOSTheme.textPrimary,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(p.dx - tp.width / 2, p.dy + radius + 2));
    }
  }

  @override
  bool shouldRepaint(covariant _FootprintMapPainter oldDelegate) {
    return oldDelegate.summary != summary;
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../config.dart';
import '../models/models.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import 'bin_widgets.dart';
import 'common.dart';
import 'task_widgets.dart';

/// Kartvy som bara visar det valda legets korgar som papperskorgsikoner i statusfärg,
/// med nummer i tömningsordningen, och legets ytor där man plockar eller blåser skräp.
class BinMap extends StatefulWidget {
  const BinMap({super.key});

  @override
  State<BinMap> createState() => _BinMapState();
}

class _BinMapState extends State<BinMap> {
  final MapController _ctrl = MapController();
  bool _ready = false;
  int? _fittedArea;
  DateTime? _fittedRoute;

  void _fit(List<LatLng> pts) {
    if (!_ready || pts.isEmpty) return;
    if (pts.length == 1) {
      _ctrl.move(pts.first, 17);
      return;
    }
    _ctrl.fitCamera(CameraFit.coordinates(
      coordinates: pts,
      padding: const EdgeInsets.fromLTRB(56, 56, 96, 190),
      maxZoom: 18,
    ));
  }

  void _scheduleFit(List<LatLng> pts) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fit(pts);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final bins = s.bins;
    final route = s.route;
    final next = s.nextBin;

    // Zooma automatiskt när leget byts eller en ny rutt räknats fram.
    if (_ready) {
      if (bins.isNotEmpty && _fittedArea != s.currentArea?.id) {
        _fittedArea = s.currentArea?.id;
        _scheduleFit(bins.map((b) => b.point).toList());
      } else if (route != null && route.createdAt != _fittedRoute && route.geometry.length > 1) {
        _fittedRoute = route.createdAt;
        _scheduleFit(route.geometry);
      }
    }

    // Tömda korgar ritas först så att kvarvarande hamnar överst.
    final sorted = [...bins]..sort((a, b) {
        int rank(Bin x) => s.isDone(x) ? 0 : (x.id == next?.id ? 2 : 1);
        return rank(a).compareTo(rank(b));
      });

    // Ytor: plocka = heldragen kant, blås = streckad kant, så att typen inte bara syns som färg.
    final polygons = <Polygon>[
      for (final t in s.tasks)
        if (t.polygon.length >= 3)
          Polygon(
            points: t.polygon,
            color: (s.isTaskDone(t) ? kDone : taskColor(t.kind)).withAlpha(60),
            borderColor: s.isTaskDone(t) ? kDone : taskColor(t.kind),
            borderStrokeWidth: 4,
            pattern:
                t.kind == TaskKind.blasa ? StrokePattern.dashed(segments: const [14, 8]) : const StrokePattern.solid(),
          ),
    ];
    final taskMarkers = <Marker>[
      for (final t in s.tasks)
        if (t.polygon.isNotEmpty)
          Marker(
            point: t.center,
            width: 64,
            height: 64,
            child: GestureDetector(
              onTap: () => showTaskSheet(context, t.id),
              child: Center(child: TaskPin(task: t, done: s.isTaskDone(t), size: 46)),
            ),
          ),
    ];

    final markers = <Marker>[
      for (final b in sorted)
        Marker(
          point: b.point,
          width: b.id == next?.id ? 76 : 64,
          height: b.id == next?.id ? 76 : 64,
          child: GestureDetector(
            onTap: () => showBinSheet(context, b.id),
            child: BinPin(
              bin: b,
              done: s.isDone(b),
              number: s.routeNumber(b),
              isNext: b.id == next?.id,
              size: b.id == next?.id ? 76 : 64,
            ),
          ),
        ),
    ];

    return Stack(
      children: [
        FlutterMap(
          mapController: _ctrl,
          options: MapOptions(
            initialCenter: bins.isNotEmpty ? bins.first.point : AppConfig.defaultCenter,
            initialZoom: 16,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onMapReady: () {
              _ready = true;
              final st = AppScope.read(context);
              _fittedArea = st.currentArea?.id;
              _fittedRoute = st.route?.createdAt;
              _scheduleFit(st.bins.map((b) => b.point).toList());
            },
          ),
          children: [
            TileLayer(
              urlTemplate: AppConfig.tileUrl,
              userAgentPackageName: AppConfig.userAgentPackageName,
            ),
            if (route != null && route.geometry.length > 1)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: route.geometry,
                    strokeWidth: 6,
                    color: kBrand,
                    borderStrokeWidth: 3,
                    borderColor: Colors.white,
                    // Streckad linje = fågelvägen (ingen gatugeometri)
                    pattern: route.roadGeometry ? const StrokePattern.solid() : const StrokePattern.dotted(),
                  ),
                ],
              ),
            if (polygons.isNotEmpty) PolygonLayer(polygons: polygons),
            if (taskMarkers.isNotEmpty) MarkerLayer(markers: taskMarkers),
            MarkerLayer(markers: markers),
            if (s.myPosition != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: s.myPosition!,
                    width: 30,
                    height: 30,
                    child: Container(
                      decoration: BoxDecoration(
                        color: kMyPosition,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 4),
                        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
                      ),
                    ),
                  ),
                ],
              ),
            const SimpleAttributionWidget(source: Text('OpenStreetMap')),
          ],
        ),
        Positioned(
          right: 12,
          top: 12,
          child: Column(
            children: [
              _MapButton(
                icon: Icons.zoom_out_map,
                tooltip: 'Visa alla korgar',
                onTap: () => _fit(bins.map((b) => b.point).toList()),
              ),
              const SizedBox(height: 12),
              _MapButton(
                icon: Icons.my_location,
                tooltip: 'Min position',
                onTap: () async {
                  final p = await AppScope.read(context).locate();
                  if (p != null && _ready) _ctrl.move(p, 18);
                },
              ),
            ],
          ),
        ),
        Positioned(left: 12, right: 12, bottom: 12, child: _NextCard(next: next)),
      ],
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: cs.surface,
        shape: CircleBorder(side: BorderSide(color: cs.onSurface, width: 2)),
        elevation: 4,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(width: 64, height: 64, child: Icon(icon, size: 32, color: cs.onSurface)),
        ),
      ),
    );
  }
}

/// Kort längst ner på kartan: nästa korg enligt rutten, med stor TÖMD-knapp.
class _NextCard extends StatelessWidget {
  const _NextCard({required this.next});

  final Bin? next;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final cs = Theme.of(context).colorScheme;
    final total = s.bins.length;
    final done = s.doneCount;

    final Widget content;
    if (total == 0) {
      content = const Text('Inga korgar i leget', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700));
    } else if (done == total) {
      content = Row(children: [
        Icon(Icons.task_alt, size: 36, color: okOn(Theme.of(context).brightness)),
        SizedBox(width: 12),
        Expanded(
            child: Text('Alla korgar i leget är tömda', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
      ]);
    } else if (next == null) {
      content = Text(
          AppConfig.routeOptimizationEnabled
              ? '${total - done} korgar kvar. Tryck OPTIMERA RUTT för ett förslag på ordning.'
              : '${total - done} korgar kvar. Tryck på en korg för att tömma den.',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600));
    } else {
      final b = next!;
      final me = s.myPosition;
      // Avståndet är fågelvägen, därför "ca".
      final away = me == null ? null : const Distance().as(LengthUnit.Meter, me, b.point);
      content = Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => showBinSheet(context, b.id),
              child: Row(
                children: [
                  BinPin(bin: b, done: false, number: s.routeNumber(b), isNext: true, size: 56),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            const Tag('NÄSTA'),
                            if (away != null) ...[
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text('ca ${formatDistance(away)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(b.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, height: 1.15)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 72,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: kOk,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                textStyle: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900, letterSpacing: 0.5),
              ),
              onPressed: () => markEmptiedWithUndo(context, b),
              icon: const Icon(Icons.check, size: 30),
              label: const Text('TÖMD'),
            ),
          ),
        ],
      );
    }

    return Material(
      color: cs.surface,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius + 4),
        side: BorderSide(color: cs.onSurface, width: 2),
      ),
      child: Padding(padding: const EdgeInsets.all(12), child: content),
    );
  }
}

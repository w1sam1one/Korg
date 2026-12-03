import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../config.dart';
import '../models/models.dart';
import '../state/app_scope.dart';
import '../theme.dart';
import '../screens/issue_screens.dart';
import 'bin_widgets.dart';
import 'issue_widgets.dart';
import 'next_card.dart';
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

    // Öppna ärenden som romber. Tryck öppnar ärendet.
    final issueMarkers = <Marker>[
      for (final i in s.issues)
        if (!i.closed)
          Marker(
            point: i.point,
            width: 60,
            height: 60,
            child: GestureDetector(
              onTap: () => openIssue(context, i.clientId),
              child: IssuePin(issue: i, size: 60),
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
            if (issueMarkers.isNotEmpty) MarkerLayer(markers: issueMarkers),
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
        Positioned(left: 12, right: 12, bottom: 12, child: NextBinCard(next: next)),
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

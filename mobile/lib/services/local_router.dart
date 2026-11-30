import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../models/models.dart';

/// Reservberäkning av tömningsordning direkt i telefonen när servern inte går att nå.
/// Närmaste granne + 2-opt på fågelvägen. Inte lika bra som OSRM (som följer gatorna),
/// men alltid tillgänglig.
class LocalRouter {
  static double haversine(LatLng a, LatLng b) {
    const r = 6371000.0;
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(b.latitude - a.latitude);
    final dLng = rad(b.longitude - a.longitude);
    final h = math.pow(math.sin(dLat / 2), 2) +
        math.cos(rad(a.latitude)) * math.cos(rad(b.latitude)) * math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.min(1.0, math.sqrt(h)));
  }

  /// Returnerar korg-id i föreslagen ordning.
  static List<int> order(List<Bin> bins, LatLng? start) {
    if (bins.length <= 1) return bins.map((b) => b.id).toList();
    final pts = <LatLng>[if (start != null) start, ...bins.map((b) => b.point)];
    final n = pts.length;
    final d = List.generate(n, (i) => List.generate(n, (j) => haversine(pts[i], pts[j])));

    // Utan startpunkt: börja i den korg som ligger längst ut.
    var first = 0;
    if (start == null) {
      var best = -1.0;
      for (var i = 0; i < n; i++) {
        final far = d[i].reduce(math.max);
        if (far > best) {
          best = far;
          first = i;
        }
      }
    }

    // Närmaste granne
    final o = <int>[first];
    final left = List.generate(n, (i) => i)..remove(first);
    while (left.isNotEmpty) {
      final cur = o.last;
      left.sort((a, b) => d[cur][a].compareTo(d[cur][b]));
      o.add(left.removeAt(0));
    }

    // 2-opt för öppen rutt, första punkten låst
    var improved = true;
    var guard = 0;
    while (improved && guard++ < 200) {
      improved = false;
      for (var i = 1; i < n - 1; i++) {
        for (var j = i + 1; j < n; j++) {
          final a = o[i - 1], b = o[i], c = o[j];
          final next = j + 1 < n ? o[j + 1] : null;
          final before = d[a][b] + (next == null ? 0 : d[c][next]);
          final after = d[a][c] + (next == null ? 0 : d[b][next]);
          if (after + 1e-9 < before) {
            final seg = o.sublist(i, j + 1).reversed.toList();
            o.replaceRange(i, j + 1, seg);
            improved = true;
          }
        }
      }
    }

    final offset = start != null ? 1 : 0;
    return [
      for (final i in o)
        if (i >= offset) bins[i - offset].id
    ];
  }

  static RoutePlan plan(List<Bin> bins, LatLng? start) {
    final ids = order(bins, start);
    final byId = {for (final b in bins) b.id: b};
    final geometry = <LatLng>[if (start != null) start, ...ids.map((id) => byId[id]!.point)];
    var dist = 0.0;
    for (var k = 0; k + 1 < geometry.length; k++) {
      dist += haversine(geometry[k], geometry[k + 1]);
    }
    return RoutePlan(
      provider: 'telefon',
      order: ids,
      distanceM: dist,
      durationS: null,
      geometry: geometry,
      roadGeometry: false,
      warnings: const ['Ingen kontakt med servern. Ordningen är beräknad i telefonen på fågelvägen.'],
      createdAt: DateTime.now(),
    );
  }
}

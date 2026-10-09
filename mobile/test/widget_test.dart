import 'package:flutter_test/flutter_test.dart';
import 'package:korgrundan/models/models.dart';
import 'package:korgrundan/services/local_router.dart';
import 'package:latlong2/latlong.dart';

Bin _bin(int id, double lat, double lng) => Bin(id: id, name: 'Korg $id', lat: lat, lng: lng);

void main() {
  test('Bin JSON tur och retur', () {
    final b = Bin.fromJson({
      'id': 7,
      'name': 'Brunnsparken',
      'lat': 57.707,
      'lng': 11.968,
      'area_id': 1,
      'area_name': 'Centrum Nord',
      'status': 'snart_full',
      'status_updated_at': '2026-10-06T08:00:00+00:00',
      'last_emptied_at': null,
      'last_emptied_by': null,
      'last_emptied_by_name': null,
      'lock_method': 'nyckel',
    });
    expect(b.status, BinStatus.snartFull);
    final again = Bin.fromJson(b.toJson());
    expect(again.status, BinStatus.snartFull);
    expect(again.statusUpdatedAt, b.statusUpdatedAt);
    expect(again.lockMethod, 'nyckel');
  });

  test('Köad händelse skickas utan lokala fält', () {
    final op = PendingOp(
      id: 'abc-123-def',
      type: 'empty',
      staffId: 2,
      binId: 7,
      at: DateTime.utc(2026, 10, 6, 8),
      createdAt: DateTime.utc(2026, 10, 6, 8),
      prevBin: const {'id': 7},
    );
    final api = op.toApi();
    expect(api.containsKey('prev_bin'), isFalse);
    expect(api.containsKey('staff_id'), isFalse);
    expect(PendingOp.fromJson(op.toJson()).prevBin, {'id': 7});
  });

  test('Lokal rutt börjar närmast personalen och tar med alla korgar', () {
    // Korgar längs en linje österut
    final bins = [
      _bin(1, 57.700, 11.960),
      _bin(2, 57.700, 11.950),
      _bin(3, 57.700, 11.970),
      _bin(4, 57.700, 11.955),
    ];
    final order = LocalRouter.order(bins, LatLng(57.700, 11.948));
    expect(order, [2, 4, 1, 3]);
  });

  test('Lokal rutt utan startpunkt besöker alla korgar en gång', () {
    final bins = [for (var i = 0; i < 15; i++) _bin(i, 57.69 + (i * 7 % 11) * 0.001, 11.95 + (i * 5 % 13) * 0.001)];
    final order = LocalRouter.order(bins, null);
    expect(order.toSet().length, 15);
    final plan = LocalRouter.plan(bins, null);
    expect(plan.roadGeometry, isFalse);
    expect(plan.geometry.length, 15);
  });
}

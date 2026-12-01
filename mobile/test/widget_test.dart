import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:korgrundan/models/models.dart';
import 'package:korgrundan/services/local_router.dart';
import 'package:korgrundan/theme.dart';
import 'package:korgrundan/widgets/bin_widgets.dart';
import 'package:latlong2/latlong.dart';

Bin _bin(int id, double lat, double lng) => Bin(id: id, name: 'Korg $id', lat: lat, lng: lng);

void main() {
  testWidgets('en korg visas som papperskorg med numret i en bricka, och en bock när den är tömd', (t) async {
    final b = _bin(1, 57.7, 11.96);
    await t.pumpWidget(MaterialApp(
      home: Row(children: [
        BinPin(bin: b, done: false, number: 7),
        BinPin(key: const Key('done'), bin: b, done: true, number: 8),
      ]),
    ));
    expect(find.byIcon(kBinIcon), findsNWidgets(2));
    expect(find.text('7'), findsOneWidget);
    expect(find.text('8'), findsNothing, reason: 'tömd korg visar bock i stället för nummer');
    expect(find.descendant(of: find.byKey(const Key('done')), matching: find.byIcon(Icons.check)), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Papperskorg, nummer 7, Korg 1, ok')), findsOneWidget);
  });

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

  test('Ytuppgift JSON tur och retur', () {
    final t = AreaTask.fromJson({
      'id': 3,
      'area_id': 1,
      'kind': 'blasa',
      'name': 'Kungsportsplatsen',
      'note': 'Innan sopmaskinen',
      'polygon': [
        [57.70, 11.96],
        [57.70, 11.97],
        [57.71, 11.97],
      ],
      'sort_order': 2,
      'last_done_at': '2026-12-01T07:00:00+00:00',
      'last_done_by': 2,
      'last_done_by_name': 'Anna',
    });
    final again = AreaTask.fromJson(t.toJson());
    expect(again.kind, TaskKind.blasa);
    expect(again.polygon, t.polygon);
    expect(again.lastDoneAt, t.lastDoneAt);
    expect(again.sortOrder, 2);
    expect(again.center.latitude, closeTo(57.7033, 0.001));
  });

  test('Korgens plats i ordningen och legets ordning följer med i JSON', () {
    final b = Bin.fromJson(Bin(id: 1, name: 'x', lat: 1, lng: 2, sortOrder: 4).toJson());
    expect(b.sortOrder, 4);
    expect(b.withEmptied(null, null, null).sortOrder, 4);
    final a = Area.fromJson({
      'id': 1,
      'name': 'Centrum Nord',
      'bin_ids': [1, 2],
      'bin_order': [2, 1],
    });
    expect(Area.fromJson(a.toJson()).binOrder, [2, 1]);
    // Äldre server utan bin_order.
    expect(Area.fromJson({'id': 1, 'name': 'x'}).binOrder, isEmpty);
  });

  test('Köad ytuppgift skickar task_id men inte det lokala tillståndet', () {
    final op = PendingOp(
      id: 'abc-123-ghi',
      type: 'task_done',
      staffId: 2,
      taskId: 3,
      at: DateTime.utc(2026, 12, 1, 8),
      createdAt: DateTime.utc(2026, 12, 1, 8),
      prevTask: const {'id': 3},
    );
    final api = op.toApi();
    expect(api['task_id'], 3);
    expect(api.containsKey('prev_task'), isFalse);
    final back = PendingOp.fromJson(op.toJson());
    expect(back.taskId, 3);
    expect(back.prevTask, {'id': 3});
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:korgrundan/state/app_scope.dart';
import 'package:korgrundan/theme.dart';
import 'package:korgrundan/widgets/bin_list.dart';

import 'app_state_test.dart' show start;

void main() {
  testWidgets('listan visar korgarna i admins ordning och ytorna med typ i text', (tester) async {
    final (state, server, _) = (await tester.runAsync(start))!;
    server.sortOrders = {2: 1, 1: 2};
    await tester.runAsync(state.refreshBins);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: AppScope(state: state, child: const Scaffold(body: BinList())),
    ));
    await tester.pump();

    expect(find.text('Ordningen är bestämd av arbetsledningen.'), findsOneWidget);
    final y1 = tester.getTopLeft(find.text('Korg 1')).dy;
    final y2 = tester.getTopLeft(find.text('Korg 2')).dy;
    expect(y2, lessThan(y1), reason: 'Korg 2 har plats 1');
    expect(find.text('NÄSTA'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Yta 11'), 200);
    expect(find.text('Ytor att städa'), findsOneWidget);
    expect(find.text('BLÅS TILL SOPMASKIN'), findsOneWidget);
    expect(find.text('PLOCKA SKRÄP'), findsOneWidget);

    // KLAR-knappen är minst 64 dp och markerar ytan som klar.
    final button = find.bySemanticsLabel('Markera ytan som klar').last;
    final size = tester.getSize(find.ancestor(of: button, matching: find.byType(FilledButton)));
    expect(size.width, greaterThanOrEqualTo(64));
    expect(size.height, greaterThanOrEqualTo(64));
    await tester.ensureVisible(button); // hela knappen ska vara inom skärmen innan trycket
    await tester.pump();
    await tester.tap(button);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(state.taskDoneCount, 1);
    expect(find.text('1 av 2 klara'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10)); // låt ÅNGRA-rutan försvinna
  });
}

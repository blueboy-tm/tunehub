import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/shared/widgets/catalog_anchor.dart';

void main() {
  testWidgets('idle anchor keeps identity and pixel offset when rows are inserted',
      (tester) async {
    final anchor = CatalogAnchor();
    addTearDown(anchor.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var ids = List.generate(100, (i) => 'row-$i');
    late StateSetter rebuild;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
        rebuild = setState;
        anchor.capture('catalog');
        final indexes = {
          for (final (i, id) in ids.indexed) ValueKey(id): i,
        };
        return ListView.builder(
          controller: controller,
          itemExtent: 60,
          itemCount: ids.length,
          findChildIndexCallback: (key) => indexes[key],
          itemBuilder: (context, i) => CatalogAnchorRow(
            key: ValueKey(ids[i]),
            anchor: anchor,
            section: 'tracks',
            identity: ids[i],
            aliases: {ids[i]},
            child: Text(ids[i]),
          ),
        );
      })),
    ));
    controller.jumpTo(620);
    await tester.pumpAndSettle();
    final row = find.text('row-10');
    final before = tester.getTopLeft(row).dy;
    rebuild(() => ids = [...ids.take(8), 'new-a', 'new-b', ...ids.skip(8)]);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(row).dy, closeTo(before, 1));
    expect(controller.offset, closeTo(740, 1));
    expect(find.byType(CatalogAnchorRow).evaluate().length, lessThan(30));
    expect(tester.takeException(), isNull);
  });
}

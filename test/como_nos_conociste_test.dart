// "¿Cómo nos conociste?" (9/12/2026): la hoja devuelve la opción y el
// detalle; "Otro" exige texto; "Prefiero no decir" devuelve 'omitido'.
import 'package:aura_app/widgets/como_nos_conociste.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<(String, String?)?> _abrir(WidgetTester tester) async {
  (String, String?)? resultado;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            resultado = await showModalBottomSheet<(String, String?)>(
              context: context,
              isScrollControlled: true,
              builder: (_) => const ComoNosConocisteSheet(),
            );
          },
          child: const Text('abrir'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('abrir'));
  await tester.pumpAndSettle();
  return resultado;
}

void main() {
  testWidgets('muestra las 7 opciones y "Listo" arranca apagado',
      (tester) async {
    await _abrir(tester);
    for (final (_, texto) in ComoNosConociste.opciones) {
      expect(find.text(texto), findsOneWidget);
    }
    final listo = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Listo'));
    expect(listo.onPressed, isNull);
  });

  testWidgets('publicidad: devuelve la opción sin detalle', (tester) async {
    (String, String?)? r;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              r = await showModalBottomSheet<(String, String?)>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const ComoNosConocisteSheet(),
              );
            },
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('origen_publicidad')));
    await tester.pump();
    expect(find.byKey(const ValueKey('origen_detalle')), findsNothing);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Listo'));
    await tester.pumpAndSettle();
    expect(r, ('publicidad', null));
  });

  testWidgets('"Otro" exige texto y lo devuelve', (tester) async {
    (String, String?)? r;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              r = await showModalBottomSheet<(String, String?)>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const ComoNosConocisteSheet(),
              );
            },
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('origen_otro')));
    await tester.tap(find.byKey(const ValueKey('origen_otro')));
    await tester.pump();
    final listo = find.widgetWithText(ElevatedButton, 'Listo');
    expect(tester.widget<ElevatedButton>(listo).onPressed, isNull);
    await tester.enterText(
        find.byKey(const ValueKey('origen_detalle')), '  Un cartel en la calle ');
    await tester.pump();
    expect(tester.widget<ElevatedButton>(listo).onPressed, isNotNull);
    await tester.ensureVisible(listo);
    await tester.tap(listo);
    await tester.pumpAndSettle();
    expect(r, ('otro', 'Un cartel en la calle'));
  });

  testWidgets('"Prefiero no decir" devuelve omitido', (tester) async {
    (String, String?)? r;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              r = await showModalBottomSheet<(String, String?)>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const ComoNosConocisteSheet(),
              );
            },
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Prefiero no decir'));
    await tester.tap(find.text('Prefiero no decir'));
    await tester.pumpAndSettle();
    expect(r, ('omitido', null));
  });

  test('qué opciones piden detalle', () {
    expect(ComoNosConociste.pideDetalle('otro'), isTrue);
    expect(ComoNosConociste.pideDetalle('estudio'), isTrue);
    expect(ComoNosConociste.pideDetalle('publicidad'), isFalse);
  });
}

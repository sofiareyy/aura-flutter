import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/aura_tokens.dart';

/// "¿Cómo nos conociste?" (9/12/2026).
///
/// La atribución de anuncios sólo existe en la web; quien se registra y
/// compra desde la app no deja rastro. Se pregunta una vez, en el Inicio,
/// a cuentas de menos de 7 días (la base decide con
/// `debo_preguntar_como_nos_conociste`). Ver 20261209180000_como_nos_conociste.sql.
class ComoNosConociste {
  const ComoNosConociste._();

  /// Opciones en el orden en que se muestran: (código en la base, texto).
  static const opciones = <(String, String)>[
    ('publicidad', 'Una publicidad en Instagram o Facebook'),
    ('instagram', 'El Instagram de Aura'),
    ('tiktok', 'TikTok'),
    ('busqueda', 'Buscando en Google o en la tienda de apps'),
    ('recomendacion', 'Me lo recomendó alguien'),
    ('estudio', 'Me lo contó mi estudio'),
    ('otro', 'Otro'),
  ];

  /// Las que piden un detalle escrito (opcional salvo en "Otro").
  static bool pideDetalle(String opcion) =>
      opcion == 'otro' || opcion == 'recomendacion' || opcion == 'estudio';

  static String pistaDetalle(String opcion) => switch (opcion) {
        'estudio' => '¿Qué estudio? (opcional)',
        'recomendacion' => '¿Quién? (opcional)',
        _ => 'Contanos cómo',
      };

  /// Pregunta si corresponde. Nunca rompe la pantalla que la llama.
  static Future<void> preguntarSiCorresponde(BuildContext context) async {
    try {
      final client = Supabase.instance.client;
      if (client.auth.currentUser == null) return;
      final debe = await client.rpc('debo_preguntar_como_nos_conociste');
      if (debe != true || !context.mounted) return;
      final respuesta = await showModalBottomSheet<(String, String?)>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AuraRadio.tarjeta)),
        ),
        builder: (_) => const ComoNosConocisteSheet(),
      );
      await client.rpc('guardar_como_nos_conociste', params: {
        'p_opcion': respuesta?.$1 ?? 'omitido',
        'p_detalle': respuesta?.$2,
      });
    } catch (e) {
      debugPrint('[ComoNosConociste] $e');
    }
  }
}

/// La hoja con las opciones. Devuelve (opción, detalle) con Navigator.pop,
/// o ('omitido', null) con "Prefiero no decir".
class ComoNosConocisteSheet extends StatefulWidget {
  const ComoNosConocisteSheet({super.key});

  @override
  State<ComoNosConocisteSheet> createState() => _ComoNosConocisteSheetState();
}

class _ComoNosConocisteSheetState extends State<ComoNosConocisteSheet> {
  String? _opcion;
  final _detalle = TextEditingController();

  @override
  void dispose() {
    _detalle.dispose();
    super.dispose();
  }

  bool get _puedeEnviar {
    if (_opcion == null) return false;
    if (_opcion == 'otro') return _detalle.text.trim().isNotEmpty;
    return true;
  }

  void _enviar() {
    final detalle = _detalle.text.trim();
    Navigator.of(context).pop((
      _opcion!,
      ComoNosConociste.pideDetalle(_opcion!) && detalle.isNotEmpty
          ? detalle
          : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '¿Cómo nos conociste?',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: AppColors.black,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Nos ayuda a saber dónde contarle a más gente sobre Aura.',
              style: TextStyle(color: AppColors.grey, fontSize: 13),
            ),
            const SizedBox(height: 12),
            RadioGroup<String>(
              groupValue: _opcion,
              onChanged: (v) => setState(() => _opcion = v),
              child: Column(
                children: [
                  for (final (codigo, texto) in ComoNosConociste.opciones)
                    RadioListTile<String>(
                      key: ValueKey('origen_$codigo'),
                      value: codigo,
                      title: Text(texto, style: const TextStyle(fontSize: 15)),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeColor: AppColors.primary,
                    ),
                ],
              ),
            ),
            if (_opcion != null && ComoNosConociste.pideDetalle(_opcion!))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: TextField(
                  key: const ValueKey('origen_detalle'),
                  controller: _detalle,
                  maxLength: 200,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: ComoNosConociste.pistaDetalle(_opcion!),
                    counterText: '',
                  ),
                ),
              ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton(
                onPressed: _puedeEnviar ? _enviar : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Listo'),
              ),
            ),
            Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(('omitido', null)),
                child: const Text('Prefiero no decir'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

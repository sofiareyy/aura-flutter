import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/theme/app_theme.dart';
import '../../services/admin_service.dart';
import '../../services/media_upload_service.dart';
import '../../utils/pricing.dart';
import '../../widgets/categorias_checklist.dart';

/// Fotos y categorías de las clases que llegan de Kumaly (9/12/2026).
///
/// Kumaly manda las clases con un "tipo" (Reformer, Mat…). El estudio carga
/// acá, UNA vez por tipo, la foto y las categorías; todas las clases de ese
/// tipo las heredan. Sin foto, la app muestra la portada del estudio. La
/// categoría decide el precio: cambiarla sólo alcanza a las clases futuras
/// sin alumnas anotadas (lo reservado queda sellado). Ver
/// `estudio_guardar_tipo_clase` en 20261209170000_kumaly_clases.sql.
class TiposClaseScreen extends StatefulWidget {
  final Map<String, dynamic> estudio;

  const TiposClaseScreen({super.key, required this.estudio});

  @override
  State<TiposClaseScreen> createState() => _TiposClaseScreenState();
}

class _TipoClase {
  final String norm;
  final String tipo;
  final String? imagenUrl;
  final List<String> categorias;
  final int proximas;

  const _TipoClase({
    required this.norm,
    required this.tipo,
    required this.imagenUrl,
    required this.categorias,
    required this.proximas,
  });

  bool get completo => imagenUrl != null && categorias.isNotEmpty;
}

class _TiposClaseScreenState extends State<TiposClaseScreen> {
  final _client = Supabase.instance.client;
  final _media = MediaUploadService();
  final _admin = AdminService();

  bool _cargando = true;
  String? _error;
  List<_TipoClase> _tipos = const [];
  List<String> _catalogo = const [];

  int get _estudioId => (widget.estudio['id'] as num).toInt();
  Map<String, int> get _precios =>
      PricingCalculator.preciosServiciosDe(widget.estudio);

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final rows = await _client
          .from('estudio_tipos_clase')
          .select('tipo_norm, tipo, imagen_url, categorias')
          .eq('estudio_id', _estudioId)
          .order('tipo', ascending: true);
      // Hora argentina como texto naive: así se guardan las fechas.
      final u = DateTime.now().toUtc().subtract(const Duration(hours: 3));
      final ahora = u.toIso8601String().replaceFirst('Z', '');
      final clases = await _client
          .from('clases')
          .select('kumaly_tipo')
          .eq('estudio_id', _estudioId)
          .eq('cancelada', false)
          .not('kumaly_tipo', 'is', null)
          .gt('fecha', ahora);
      final conteo = <String, int>{};
      for (final c in clases as List) {
        final t = c['kumaly_tipo']?.toString();
        if (t != null) conteo[t] = (conteo[t] ?? 0) + 1;
      }
      final catalogo = await _admin.listStudyCategories();
      final tipos = (rows as List).map((r) {
        final cats = (r['categorias'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList() ??
            <String>[];
        final norm = r['tipo_norm'].toString();
        return _TipoClase(
          norm: norm,
          tipo: r['tipo'].toString(),
          imagenUrl: (r['imagen_url'] as String?)?.trim().isEmpty ?? true
              ? null
              : r['imagen_url'] as String,
          categorias: cats,
          proximas: conteo[norm] ?? 0,
        );
      }).toList()
        // Lo que falta configurar, primero.
        ..sort((a, b) {
          if (a.completo != b.completo) return a.completo ? 1 : -1;
          return a.tipo.toLowerCase().compareTo(b.tipo.toLowerCase());
        });
      if (!mounted) return;
      setState(() {
        _tipos = tipos;
        _catalogo = catalogo;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No pudimos cargar tus clases. Probá de nuevo.';
        _cargando = false;
      });
    }
  }

  Future<void> _editar(_TipoClase tipo) async {
    final guardado = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _EditarTipoSheet(
        estudioId: _estudioId,
        tipo: tipo,
        catalogo: _catalogo,
        precios: _precios,
        media: _media,
      ),
    );
    if (guardado == true) await _cargar();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Fotos y categorías'),
        backgroundColor: AppColors.background,
        foregroundColor: AppColors.black,
        elevation: 0,
      ),
      body: SafeArea(child: _cuerpo()),
    );
  }

  Widget _cuerpo() {
    if (_cargando) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _cargar, child: const Text('Reintentar')),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        const Text(
          'Tus clases llegan solas desde Kumaly. Cargá una foto y la '
          'categoría de cada tipo de clase, una sola vez: todas las clases '
          'de ese tipo las toman. Sin foto, mostramos la portada de tu '
          'estudio.',
          style: TextStyle(color: AppColors.grey, fontSize: 13, height: 1.4),
        ),
        const SizedBox(height: 16),
        if (_tipos.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'Todavía no llegó ninguna clase de Kumaly. Cuando lleguen, '
              'vas a ver acá cada tipo de clase.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.mutedText),
            ),
          )
        else
          for (final t in _tipos) ...[
            _TipoTile(tipo: t, precios: _precios, onTap: () => _editar(t)),
            const SizedBox(height: 10),
          ],
      ],
    );
  }
}

class _TipoTile extends StatelessWidget {
  final _TipoClase tipo;
  final Map<String, int> precios;
  final VoidCallback onTap;

  const _TipoTile({
    required this.tipo,
    required this.precios,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final faltan = <String>[
      if (tipo.imagenUrl == null) 'foto',
      if (tipo.categorias.isEmpty) 'categoría',
    ];
    final cats = tipo.categorias
        .map((c) => precios.containsKey(c) ? '$c · ${precios[c]} cr' : c)
        .join(', ');
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _Miniatura(url: tipo.imagenUrl),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tipo.tipo,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: AppColors.black,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cats.isEmpty ? 'Sin categoría' : cats,
                      style: const TextStyle(color: AppColors.grey, fontSize: 13),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${tipo.proximas} ${tipo.proximas == 1 ? 'clase próxima' : 'clases próximas'}',
                      style: const TextStyle(
                        color: AppColors.mutedText,
                        fontSize: 12,
                      ),
                    ),
                    if (faltan.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Falta ${faltan.join(' y ')}',
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.grey),
            ],
          ),
        ),
      ),
    );
  }
}

class _Miniatura extends StatelessWidget {
  final String? url;
  const _Miniatura({required this.url});

  @override
  Widget build(BuildContext context) {
    const lado = 56.0;
    final vacio = Container(
      width: lado,
      height: lado,
      decoration: BoxDecoration(
        color: const Color(0xFFF1ECE7),
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Icon(Icons.image_outlined, color: AppColors.grey),
    );
    if (url == null) return vacio;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        url!,
        width: lado,
        height: lado,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => vacio,
      ),
    );
  }
}

class _EditarTipoSheet extends StatefulWidget {
  final int estudioId;
  final _TipoClase tipo;
  final List<String> catalogo;
  final Map<String, int> precios;
  final MediaUploadService media;

  const _EditarTipoSheet({
    required this.estudioId,
    required this.tipo,
    required this.catalogo,
    required this.precios,
    required this.media,
  });

  @override
  State<_EditarTipoSheet> createState() => _EditarTipoSheetState();
}

class _EditarTipoSheetState extends State<_EditarTipoSheet> {
  final _client = Supabase.instance.client;
  late String? _foto = widget.tipo.imagenUrl;
  late final List<String> _cats = List<String>.of(widget.tipo.categorias);
  bool _subiendo = false;
  bool _guardando = false;
  String? _error;

  List<String> get _disponibles => <String>{
        ...widget.catalogo,
        ..._cats,
      }.toList()
        ..sort();

  Future<void> _cambiarFoto() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return;
    setState(() {
      _subiendo = true;
      _error = null;
    });
    try {
      final url = await widget.media.pickAndUpload(
        bucket: 'study-media',
        folder: 'class-media',
        userId: uid,
      );
      if (url != null && mounted) setState(() => _foto = url);
    } catch (_) {
      if (mounted) setState(() => _error = 'No pudimos subir la foto.');
    } finally {
      if (mounted) setState(() => _subiendo = false);
    }
  }

  Future<Map<String, dynamic>> _rpc({required bool preview}) async {
    final res = await _client.rpc('estudio_guardar_tipo_clase', params: {
      'p_estudio_id': widget.estudioId,
      'p_tipo_norm': widget.tipo.norm,
      'p_imagen_url': _foto,
      'p_categorias': _cats,
      'p_solo_preview': preview,
    });
    return Map<String, dynamic>.from(res as Map);
  }

  Future<void> _guardar() async {
    setState(() {
      _guardando = true;
      _error = null;
    });
    try {
      final prev = await _rpc(preview: true);
      final selladas = (prev['clases_selladas'] as num?)?.toInt() ?? 0;
      final conCategoria = (prev['clases_categoria'] as num?)?.toInt() ?? 0;
      if (selladas > 0 && mounted) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Clases con alumnas anotadas'),
            content: Text(
              'La categoría y el precio nuevos se aplican a $conCategoria '
              '${conCategoria == 1 ? 'clase' : 'clases'}. '
              '$selladas ${selladas == 1 ? 'clase ya tiene' : 'clases ya tienen'} '
              'alumnas anotadas y ${selladas == 1 ? 'queda' : 'quedan'} con el '
              'precio que reservaron. La foto cambia en todas.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Guardar'),
              ),
            ],
          ),
        );
        if (ok != true) {
          if (mounted) setState(() => _guardando = false);
          return;
        }
      }
      await _rpc(preview: false);
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _guardando = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'No pudimos guardar. Probá de nuevo.';
          _guardando = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.tipo.tipo,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppColors.black,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                _Miniatura(url: _foto),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _subiendo || _guardando ? null : _cambiarFoto,
                        icon: _subiendo
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.photo_outlined, size: 18),
                        label: Text(_foto == null ? 'Subir foto' : 'Cambiar foto'),
                      ),
                      if (_foto != null)
                        TextButton(
                          onPressed: _guardando
                              ? null
                              : () => setState(() => _foto = null),
                          child: const Text('Quitar'),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            CategoriasChecklist(
              label: 'Categorías (máx 5)',
              disponibles: _disponibles,
              seleccionadas: _cats,
              precios: widget.precios,
              onToggle: (c, marcada) => setState(
                () => CategoriasChecklist.aplicarToggle(
                  _cats,
                  c,
                  marcada,
                  precios: widget.precios,
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'La categoría decide el precio. Si la cambiás, las clases que '
              'ya tienen alumnas anotadas quedan con el precio que reservaron.',
              style: TextStyle(color: AppColors.mutedText, fontSize: 12),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Colors.red)),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton(
                onPressed: _guardando || _subiendo ? null : _guardar,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
                child: _guardando
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Guardar'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

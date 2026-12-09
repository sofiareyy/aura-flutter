import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/aura_tokens.dart';
import '../../models/estudio.dart';
import '../../providers/app_provider.dart';
import '../../services/aviso_alumnos_service.dart';
import '../../services/clases_service.dart';
import '../../services/estudios_service.dart';
import '../../services/location_service.dart';
import '../../services/notificaciones_service.dart';
import '../../services/reservas_service.dart';
import '../../services/studio_geo_service.dart';
import '../../utils/bono_cartel.dart';
import '../../utils/categorias_con_oferta.dart';
import '../../utils/vidriera_inicio.dart';
import '../../utils/grilla_responsive.dart';
import '../../utils/clases_tomables.dart';
import '../../widgets/foto_red.dart';
import '../../widgets/titulo_seccion.dart';
import '../../widgets/organizadores_links.dart';
import '../../widgets/aura_skeleton.dart';
import '../../widgets/como_nos_conociste.dart';
import '../../widgets/registro_muro.dart';
import '../../utils/categoria_de_clase.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _clasesService = ClasesService();
  final _estudiosService = EstudiosService();
  final _locationService = LocationService();
  final _studioGeoService = StudioGeoService();

  /// Invitado del modo visita: ve el catálogo del home (clases de la semana,
  /// experiencias, estudios cerca) pero no las cards personales. Todas las
  /// cargas de datos ya cortan solas con `uid.isEmpty`.
  bool get esInvitado => Supabase.instance.client.auth.currentUser == null;

  List<Map<String, dynamic>> _proximasClases = [];
  List<Map<String, dynamic>> _experiencias = [];
  List<Map<String, dynamic>> _sugerencias = [];

  /// "VOLVÉ A TUS ESTUDIOS": próximas clases de los estudios donde ya reservó.
  /// Vacía = la sección no se dibuja (usuaria nueva, o ya reservó todo).
  List<Map<String, dynamic>> _misEstudios = [];
  final _reservasService = ReservasService();
  // Próxima reserva del usuario dentro de las próximas 24 h (para el QR de hoy).
  Map<String, dynamic>? _proximaReserva;
  List<Estudio> _estudios = [];
  List<String> _categorias = const ['Todos'];
  final _avisoService = AvisoAlumnosService();
  bool _loading = true;
  bool _bannerDismissed = false;

  /// Clases extra que pidió la usuaria con "Ver más clases". La vidriera
  /// arranca en [clasesEnLaVidrieraPara] y suma de a [kMasClasesPorToque]:
  /// "Ver todas" abría las 50 de una y la sección dejaba de ser vidriera
  /// (1/10/2026).
  int _clasesExtra = 0;
  bool _tieneHistorialCreditos = true;
  int _unreadNotifs = 0;
  String _categoriaSeleccionada = 'Todos';
  AuraLocationState _locationState = const AuraLocationState(
    status: AuraLocationStatus.unknown,
  );

  /// El Inicio nunca pide permiso de ubicación: sólo la usa si ya está dado
  /// (desde el mapa o de antes). Se mira el permiso real del sistema, no un
  /// flag propio: antes, aceptar en el mapa no le avisaba al Inicio y la
  /// tarjeta seguía pidiendo (21/9/2026).
  Future<void> _restaurarUbicacionSiPermitida() async {
    final state = await _locationService.getLocationSiYaPermitida();
    if (!mounted) return;
    setState(() => _locationState = state);
  }

  @override
  void initState() {
    super.initState();
    _cargar();
    _checkBannerDismissed();
    _restaurarUbicacionSiPermitida();
    // Primero el cartel del bono y después, si corresponde, "¿Cómo nos
    // conociste?": nunca dos ventanas a la vez.
    _maybeMostrarBono().then((_) {
      if (mounted) ComoNosConociste.preguntarSiCorresponde(context);
    });
  }

  /// Cartel del bono de bienvenida: la primera vez que abre el home teniendo
  /// créditos de regalo sin usar.
  ///
  /// Sin esto el bono no existe: ya pasó (medido el 14/9/2026) que de 11
  /// regalos manuales de créditos, 4 quedaron intactos porque nadie se
  /// enteró. La campanita y el mail avisan afuera; esto es lo que lo pone
  /// adelante de los ojos de quien sí entró.
  ///
  /// El flag se guarda POR CUENTA, no por dispositivo: si se comparte el
  /// teléfono, la segunda persona también tiene que ver el suyo.
  Future<void> _maybeMostrarBono() async {
    try {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid == null) return; // invitada: no tiene bono
      final prefs = await SharedPreferences.getInstance();
      final clave = 'bono_cartel_visto_$uid';
      if (prefs.getBool(clave) == true) return;

      final res = await Supabase.instance.client.rpc('mi_bono');
      final bono = BonoCartel.leer(res);
      if (bono == null) return; // sin bono, ya usado o vencido
      final restante = bono.restante;
      final vence = bono.venceEl;

      await prefs.setBool(clave, true);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          // Token, no un número a mano: el Inicio tiene un test que falla si
          // aparece un radio crudo nuevo (fue la auditoría de diseño del 4/9).
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
          ),
          title: Text('🧡 Tenés $restante créditos de regalo'),
          content: Text(
            vence == null
                ? 'Ya están en tu cuenta y alcanzan para una clase. '
                      'Elegí el estudio que quieras y reservá tu lugar.'
                : 'Ya están en tu cuenta y alcanzan para una clase. '
                      'Podés usarlos hasta el ${DateFormat('d/M').format(vence)}.',
            style: const TextStyle(height: 1.45),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Después'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                context.go('/explorar');
              },
              child: const Text('Ver clases'),
            ),
          ],
        ),
      );
    } catch (_) {
      // Nunca romper el home por el cartel.
    }
  }

  Future<void> _checkBannerDismissed() async {
    final prefs = await SharedPreferences.getInstance();
    final dismissedDate = prefs.getString('credits_expiry_banner_dismissed');
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    if (dismissedDate == today && mounted) {
      setState(() => _bannerDismissed = true);
    }
  }

  Future<void> _dismissBanner() async {
    setState(() => _bannerDismissed = true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'credits_expiry_banner_dismissed',
      DateFormat('yyyy-MM-dd').format(DateTime.now()),
    );
  }

  /// Busca la reserva activa más próxima y, si cae dentro de las próximas
  /// 24 h, la deja lista para la tarjeta "Tu QR de hoy". getReservasUsuario ya
  /// devuelve solo reservas activas y futuras, ordenadas por fecha.
  Future<void> _cargarProximaReserva() async {
    try {
      final reservas = await _reservasService.getReservasUsuario();
      const argOffset = Duration(hours: -3);
      final ahora = DateTime.now().toUtc().add(argOffset);
      final limite = ahora.add(const Duration(hours: 24));
      Map<String, dynamic>? mejor;
      DateTime? mejorFecha;
      for (final r in reservas) {
        final fechaStr = (r['clases'] as Map?)?['fecha']?.toString() ?? '';
        final parsed = DateTime.tryParse(fechaStr);
        if (parsed == null) continue;
        final fecha = parsed.isUtc ? parsed.add(argOffset) : parsed;
        if (fecha.isAfter(limite)) continue; // más allá de 24 h
        if ((r['codigo_qr']?.toString() ?? '').isEmpty) continue;
        if (mejorFecha == null || fecha.isBefore(mejorFecha)) {
          mejor = r;
          mejorFecha = fecha;
        }
      }
      if (mounted) setState(() => _proximaReserva = mejor);
    } catch (_) {
      // Sin QR destacado si falla.
    }
  }

  Future<void> _cargar() async {
    if (mounted) setState(() => _loading = true);

    final provider = context.read<AppProvider>();

    try {
      await provider.cargarUsuario();
      // Schedule credits expiry notifications after user is loaded
      final vencimiento = provider.usuario?.creditosVencimiento;
      if (vencimiento != null) {
        NotificacionesService.instance
            .scheduleCreditsExpiryReminder(expiresAt: vencimiento)
            .ignore();
      }
      // Detectar si el usuario tiene historial de créditos (solo cuando tiene 0)
      if ((provider.usuario?.creditos ?? 0) == 0) {
        final uid = Supabase.instance.client.auth.currentUser?.id;
        if (uid != null) {
          try {
            final historial = await Supabase.instance.client
                .from('creditos_movimientos')
                // La columna es `user_id`, no `usuario_id`. Con el nombre
                // viejo esto tiraba 42703, caia en el catch de abajo (que
                // asume "tiene historial") y el usuario nuevo nunca veia el
                // estado de bienvenida en el home.
                .select('id')
                .eq('user_id', uid)
                .limit(1);
            if (mounted) {
              setState(
                () => _tieneHistorialCreditos = (historial as List).isNotEmpty,
              );
            }
          } catch (_) {
            // Si falla, asumimos que tiene historial para no mostrar el estado de nuevo usuario
          }
        }
      } else {
        if (mounted) setState(() => _tieneHistorialCreditos = true);
      }
      // Cargar notificaciones no leídas (non-blocking)
      _avisoService.getUnreadCount().then((count) {
        if (mounted) setState(() => _unreadNotifs = count);
      }).ignore();

      final results = await Future.wait([
        // 200 desde el 1/10/2026 (era 50, y antes 5).
        //
        // No es sólo para llenar la vidriera: los CHIPS de categoría salen de
        // estas clases, así que el limit decide qué categorías existen en el
        // Inicio. Con 50 la ventana llegaba hasta las 19:00 de HOY: una
        // categoría cuyas clases empiezan mañana no tenía chip. Medido: 50 →
        // hoy, 120 → 4 días, 200 → 5 días, 300 → 7. A 200 la respuesta pesa
        // unos 30 KB, que es barato para no volver a perder una categoría.
        _clasesService.getProximasClases(limit: 200),
        _estudiosService.getCategorias(),
        _estudiosService.getEstudios(),
        // Las experiencias también cuentan para los chips.
        _clasesService.getProximasExperiencias(limit: 60),
      ]);
      final clases = results[0] as List<Map<String, dynamic>>;
      final categorias = results[1] as List<String>;
      final estudios = results[2] as List<Estudio>;
      final experiencias = results[3] as List<Map<String, dynamic>>;
      clases.sort((a, b) {
        final fechaA = DateTime.tryParse(a['fecha']?.toString() ?? '');
        final fechaB = DateTime.tryParse(b['fecha']?.toString() ?? '');
        if (fechaA == null && fechaB == null) return 0;
        if (fechaA == null) return 1;
        if (fechaB == null) return -1;
        return fechaA.compareTo(fechaB);
      });
      if (mounted) {
        setState(() {
          _proximasClases = clases;
          _experiencias = experiencias;
          _estudios = estudios;
          // Los chips salen de las clases que se acaban de cargar, no del
          // catálogo: así ninguno lleva a una pantalla vacía. Antes se
          // mostraban las 13 categorías y seis no tenían ni una clase —
          // incluida "GRATIS", que está desactivada en la base y se colaba
          // porque la consulta del catálogo no mira `activa` (4/9/2026).
          _categorias = categoriasConOferta(
            catalogo: categorias,
            // Las EXPERIENCIAS también cuentan (17/9): se pedían aparte y no
            // entraban al cálculo, así que una categoría que sólo tiene
            // experiencias —Cerámica -- se quedaba sin chip en el Inicio.
            clases: [...clases, ...experiencias],
          );
          _categoriaSeleccionada = categoriaValida(
            _categoriaSeleccionada,
            _categorias,
          );
        });
      }
      _cargarSugerencias().ignore();
      _cargarMisEstudios().ignore();
      _cargarProximaReserva().ignore();
    } catch (_) {
      // Dejamos UI vacia si falla la carga.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _cargarMisEstudios() async {
    final uid = context.read<AppProvider>().userId;
    if (uid.isEmpty) return;
    final clases = await _clasesService.getClasesDeMisEstudios(userId: uid);
    if (mounted) setState(() => _misEstudios = clases);
  }

  Future<void> _cargarSugerencias() async {
    final provider = context.read<AppProvider>();
    final uid = provider.userId;
    if (uid.isEmpty) return;
    final sugerencias = await _clasesService.getClasesSugeridas(userId: uid);
    if (mounted) setState(() => _sugerencias = sugerencias);
  }

  Future<void> _mostrarNotificaciones() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _NotificacionesSheet(
        service: _avisoService,
        onLeidas: () {
          if (mounted) setState(() => _unreadNotifs = 0);
        },
      ),
    );
  }

  String _saludo() {
    final hora = DateTime.now().hour;
    if (hora < 12) return 'Buenos días';
    if (hora < 18) return 'Buenas tardes';
    return 'Buenas noches';
  }

  @override
  Widget build(BuildContext context) {
    // Hora Argentina (UTC-3) en frame UTC, independiente del timezone del device.
    final ahora = DateTime.now().toUtc().subtract(const Duration(hours: 3));
    final finSemana = ahora.add(const Duration(days: 7));
    // Sólo lo que TODAVÍA SE PUEDE TOMAR.
    //
    // El pozo de clases se filtra por fecha en la CONSULTA, o sea una sola vez
    // al cargar la pantalla. Si el Inicio queda abierto un rato, las que ya
    // arrancaron se siguen dibujando. Medido contra la oferta real: a las dos
    // horas de tener la pantalla abierta, 6 de las 50 clases cargadas ya
    // empezaron, y con una vidriera de 6 tarjetas eso puede ser la sección
    // entera ofreciendo cosas que ya pasaron. Ahora se refiltra en cada
    // build, igual que ya hacía "Clases esta semana" (4/9/2026).
    final ofrecibles = clasesTomables(_proximasClases, ahora: ahora);
    final clasesFiltradas = _categoriaSeleccionada == 'Todos'
        ? ofrecibles
        // Por la categoría de la CLASE, no del estudio (9/9/2026). Rock
        // Studios es Spinning Y Pilates: filtrando por Pilates salían sus
        // clases de spinning, porque se miraba el perfil del estudio.
        : ofrecibles
              .where((c) => claseEsDeCategoria(c, _categoriaSeleccionada))
              .toList();
    // Máximo 2 por estudio (16/11/2026): ver `conTopePorEstudio`.
    final clasesEstaSemana = conTopePorEstudio(
      clasesFiltradas.where((clase) {
        // Las fechas en DB estan en hora Argentina sin marker; forzamos UTC con
        // 'Z' para comparar en el mismo frame que 'ahora'.
        final raw = clase['fecha']?.toString() ?? '';
        final fecha = DateTime.tryParse('${raw.replaceFirst(' ', 'T')}Z');
        if (fecha == null) return false;
        return !fecha.isBefore(ahora) && !fecha.isAfter(finSemana);
      }).toList(),
    );
    // Las EXPERIENCIAS también siguen el chip (20/10/2026). Se dibujaban
    // desde `_experiencias` sin filtrar: tocabas "Yoga" y la sección no se
    // movía, así que el chip parecía roto. Mismo criterio que las clases —
    // por la categoría de la EXPERIENCIA, no la del estudio.
    final experienciasFiltradas = _categoriaSeleccionada == 'Todos'
        ? _experiencias
        : _experiencias
              .where((e) => claseEsDeCategoria(e, _categoriaSeleccionada))
              .toList();
    final estudiosFiltrados = _categoriaSeleccionada == 'Todos'
        ? _estudios
        : _estudios
              .where(
                (estudio) => estudio.tieneCategoria(_categoriaSeleccionada),
              )
              .toList();
    // La vidriera del final: LAS PRÓXIMAS POCAS, no las 50 cargadas.
    //
    // Antes esta sección listaba `clasesFiltradas` entera. Medido con las
    // medidas reales de la tarjeta, eso daba **21 pantallas de scroll en el
    // celular** para una sección que es la última del Inicio: dejaba de ser
    // vidriera y pasaba a ser un catálogo volcado al final (4/9/2026).
    //
    // El primer recorte fue "una por estudio", que forzaba 6 estudios
    // distintos. Sofía corrigió el criterio: lo que importa es que sean las
    // próximas clases que todavía se pueden tomar, y repetir estudio no
    // molesta. Así que ahora es por fecha, con un tope blando de 3 por
    // estudio: si hay con qué completar, entran otros lugares; si no hay, se
    // repite antes que dejar la sección corta.
    //
    // Ese tope hoy NO recorta nada: simulando la oferta real cada 6 horas
    // durante 6 días, ninguno de los 25 momentos tenía más de 3 clases del
    // mismo estudio entre las 6 primeras, y siempre había al menos 3 estudios
    // distintos. O sea que hoy se comporta exactamente como "las próximas 6
    // por fecha"; el tope está para el día que un estudio cargue un bloque
    // largo de horarios seguidos.
    //
    // Se sacan las que ya están arriba en "Volvé a tus estudios": con 6
    // tarjetas, repetir una se nota. NO se deduplica contra "Clases esta
    // semana" a propósito: hoy las dos salen del mismo pozo de 50 clases
    // —todas caen dentro de los 7 días— así que excluirlas dejaría esta
    // sección VACÍA.
    final yaArriba = _misEstudios
        .map((c) => (c['id'] as num?)?.toInt())
        .whereType<int>()
        .toSet();
    // El candidato a la vidriera; cuántas entran se decide abajo, cuando se
    // sabe el ancho (las columnas mandan, para no dejar filas a medias).
    final candidatasVidriera = clasesFiltradas
        .where((c) => !yaArriba.contains((c['id'] as num?)?.toInt()))
        .toList();

    // 10 en vez de 6 (17/9): es un carrusel, así que no agrega filas — sólo
    // deja seguir deslizando en vez de cortar cuando todavía hay estudios.
    final estudiosCerca = _studioGeoService
        .sortByDistance(estudiosFiltrados, _locationState.position)
        .take(10)
        .toList();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: RefreshIndicator(
        color: AppColors.primary,
        onRefresh: _cargar,
        child: Consumer<AppProvider>(
          builder: (context, provider, _) {
            final usuario = provider.usuario;
            return LayoutBuilder(
              builder: (context, restricciones) {
                // Contener el ancho: sin esto, en un monitor de 1920 la
                // tarjeta ocupaba toda la pantalla. El +40 son los 20 px de
                // padding de cada lado, para que el CONTENIDO tope en 1200.
                final anchoCaja = restricciones.maxWidth < anchoMaxVidriera + 40
                    ? restricciones.maxWidth
                    : anchoMaxVidriera + 40;
                final columnas = columnasVidriera(anchoCaja - 40);
                // La próxima clase de CADA estudio, en la rueda del día
                // (15/10/2026). El tamaño sale de cuántos estudios hay, no de
                // un número fijo: si mañana son 25, entran los 25.
                //
                // Antes eran "las N más próximas por fecha" con tope de 3 por
                // estudio, y medido con la oferta real eso cubría las tres
                // primeras horas de la mañana siguiente: un estudio que abre
                // a la tarde no aparecía nunca. Ver `utils/vidriera_inicio`.
                final base = vidrieraDelDia(
                  clases: candidatasVidriera,
                  hoy: DateTime.now(),
                );
                // "Ver más clases" vuelve a ser cronológico: la vidriera
                // reparte, el "mostrame más" sigue el catálogo por fecha.
                final vidriera = [
                  ...base,
                  ...masClasesDespuesDe(
                    candidatasVidriera,
                    base,
                    cuantas: _clasesExtra,
                  ),
                ];
                return Center(
                  child: SizedBox(
                    width: anchoCaja,
                    child: CustomScrollView(
                      slivers: [
                        SliverToBoxAdapter(
                          child: SafeArea(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _saludo(),
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodyMedium
                                              ?.copyWith(
                                                color: AppColors.grey,
                                                fontSize: AuraTipo.cuerpo,
                                              ),
                                        ),
                                        const SizedBox(height: 2),
                                        RichText(
                                          text: TextSpan(
                                            style: Theme.of(context)
                                                .textTheme
                                                .headlineSmall
                                                ?.copyWith(
                                                  color: AppColors.black,
                                                  fontSize: AuraTipo.titulo,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                            children: [
                                              TextSpan(
                                                text:
                                                    usuario?.nombre
                                                        .split(' ')
                                                        .first ??
                                                    'Bienvenida',
                                              ),
                                              const TextSpan(text: ' ✦'),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  // El invitado no tiene notificaciones: se oculta la
                                  // campana en vez de abrirle un panel vacío.
                                  if (!esInvitado)
                                    Stack(
                                      alignment: Alignment.topRight,
                                      children: [
                                        IconButton(
                                          onPressed: _mostrarNotificaciones,
                                          icon: const Icon(
                                            Icons.notifications_outlined,
                                            color: AppColors.black,
                                          ),
                                        ),
                                        if (_unreadNotifs > 0)
                                          Positioned(
                                            top: 8,
                                            right: 8,
                                            child: Container(
                                              width: 9,
                                              height: 9,
                                              decoration: const BoxDecoration(
                                                color: AppColors.primary,
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  const SizedBox(width: 4),
                                  GestureDetector(
                                    // Invitado: el avatar abre el muro cerrable, no lo
                                    // manda a /login.
                                    onTap: () => esInvitado
                                        ? RegistroMuro.mostrar(
                                            context,
                                            motivo: MuroMotivo.perfil,
                                          )
                                        : context.go('/perfil'),
                                    child: Container(
                                      width: 44,
                                      height: 44,
                                      decoration: const BoxDecoration(
                                        color: AppColors.primary,
                                        shape: BoxShape.circle,
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        _initial(usuario?.nombre),
                                        style: const TextStyle(
                                          color: AppColors.white,
                                          fontWeight: FontWeight.w700,
                                          fontSize: AuraTipo.titulo,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                            // Invitado: donde va la card de créditos (que no tiene) va
                            // la invitación a crear cuenta. El resto del home —clases
                            // de la semana, experiencias, estudios cerca— lo ve igual.
                            child: esInvitado
                                ? _InvitadoCard(
                                    onCrearCuenta: () =>
                                        context.push('/register'),
                                    onIngresar: () => context.push('/login'),
                                  )
                                : usuario == null || (usuario.creditos) > 0
                                ? _PlanCard(usuario: usuario)
                                : !_tieneHistorialCreditos
                                ? _NuevoUsuarioCard(
                                    onVerPacks: () =>
                                        context.push('/comprar-creditos'),
                                  )
                                : _SinCreditosCard(
                                    onComprar: () =>
                                        context.push('/comprar-creditos'),
                                    onVerReservas: () =>
                                        context.go('/mis-reservas'),
                                  ),
                          ),
                        ),
                        // ── Tu QR de hoy (reserva dentro de las próximas 24 h) ──────
                        if (_proximaReserva != null)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                              child: _ProximaReservaCard(
                                reserva: _proximaReserva!,
                                onVerQr: () {
                                  final qr =
                                      _proximaReserva!['codigo_qr']
                                          ?.toString() ??
                                      '';
                                  if (qr.isNotEmpty) {
                                    context.push(
                                      '/reserva-confirmada/${Uri.encodeComponent(qr)}',
                                    );
                                  }
                                },
                              ),
                            ),
                          ),
                        // ── Credits expiry banner ─────────────────────────────
                        if (!_bannerDismissed && usuario != null) ...[
                          SliverToBoxAdapter(
                            child: Builder(
                              builder: (ctx) {
                                final venc = usuario.creditosVencimiento;
                                if (venc == null)
                                  return const SizedBox.shrink();
                                final dias = venc
                                    .difference(DateTime.now())
                                    .inDays;
                                if (dias < 0 || dias > 7)
                                  return const SizedBox.shrink();
                                return Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    12,
                                    20,
                                    0,
                                  ),
                                  child: _CreditosExpiryBanner(
                                    dias: dias,
                                    creditos: usuario.creditos,
                                    onDismiss: _dismissBanner,
                                    onExplorar: () => context.go('/explorar'),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                        // VOLVÉ A TUS ESTUDIOS (4/9/2026): retención. Va
                        // acá, entre lo personal (tu próxima clase) y las
                        // herramientas de búsqueda, y ARRIBA de los chips a
                        // propósito: los chips filtran por categoría lo de
                        // abajo, y esta sección es personal — filtrarla la
                        // dejaría vacía casi siempre. Se oculta sola si la
                        // usuaria no reservó nunca.
                        if (_misEstudios.isNotEmpty) ...[
                          const SliverToBoxAdapter(
                            child: TituloSeccion('VOLVÉ A TUS ESTUDIOS'),
                          ),
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: altoCarruselVidriera,
                              child: ListView.builder(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.only(left: 20),
                                itemCount: _misEstudios.length,
                                itemBuilder: (context, index) {
                                  final clase = _misEstudios[index];
                                  return SizedBox(
                                    width: 320,
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 14),
                                      child: HomeNearbyClassCard(
                                        clase: clase,
                                        onTap: () => context.push(
                                          '/clase/${clase['id']}',
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                            child: SizedBox(
                              height: 40,
                              child: ListView(
                                scrollDirection: Axis.horizontal,
                                children: _categorias
                                    .map(
                                      (categoria) => Padding(
                                        padding: const EdgeInsets.only(
                                          right: 12,
                                        ),
                                        child: _CategoryChip(
                                          label: categoria,
                                          active:
                                              _categoriaSeleccionada ==
                                              categoria,
                                          onTap: () => setState(() {
                                            _categoriaSeleccionada = categoria;
                                          }),
                                        ),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                          ),
                        ),
                        // ── Card estudio asociado (alumno directo) ──────────
                        if (provider.estudioAsociado != null)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                              child: _EstudioAsociadoCard(
                                estudio: provider.estudioAsociado!,
                                onTap: () => context.push(
                                  '/estudio/${provider.estudioAsociado!.id}',
                                ),
                                onVerClases: () => context.push(
                                  '/estudio/${provider.estudioAsociado!.id}',
                                ),
                              ),
                            ),
                          ),
                        // "CERCA TUYO" existe SÓLO con permiso de ubicación
                        // (13/10/2026).
                        //
                        // Antes, sin permiso, se seguía dibujando con el
                        // título "ESTUDIOS". Pero sin posición
                        // `sortByDistance` deja todas las distancias en null
                        // y la sección queda siendo los primeros 10 de la
                        // MISMA lista que la sección "ESTUDIOS" de más abajo:
                        // mismo título, mismas tarjetas, mismo "Ver todo", y
                        // la de abajo además los muestra todos. Dos secciones
                        // iguales, una arriba de la otra.
                        //
                        // Eso es lo que veía quien no da permiso, que en la
                        // web es casi todo el mundo. Con permiso las dos sí
                        // dicen cosas distintas: ésta ordena por distancia y
                        // muestra a cuántas cuadras queda cada uno.
                        if (_locationState.granted) ...[
                          SliverToBoxAdapter(
                            child: TituloSeccion(
                              'CERCA TUYO',
                              accion: 'Ver todo',
                              onAccion: () => context.go('/explorar'),
                            ),
                          ),
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                              child: estudiosCerca.isEmpty
                                  ? const _EmptyNearbyCard()
                                  : SizedBox(
                                      height: 204,
                                      child: ListView.builder(
                                        scrollDirection: Axis.horizontal,
                                        itemCount: estudiosCerca.length,
                                        itemBuilder: (context, index) {
                                          final nearby = estudiosCerca[index];
                                          return SizedBox(
                                            width: 220,
                                            child: Padding(
                                              padding: const EdgeInsets.only(
                                                right: 14,
                                              ),
                                              child: _NearbyStudyCard(
                                                estudio: nearby.estudio,
                                                distanceLabel: _studioGeoService
                                                    .formatDistance(
                                                      nearby.distanceKm,
                                                    ),
                                                onTap: () => context.push(
                                                  '/estudio/${nearby.estudio.id}',
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                            ),
                          ),
                        ],
                        if (_sugerencias.isNotEmpty) ...[
                          SliverToBoxAdapter(
                            child: TituloSeccion(
                              'PARA VOS ✨',
                              accion: 'Ver más',
                              onAccion: () => context.go('/explorar'),
                              separar: false,
                            ),
                          ),
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: altoCarruselVidriera,
                              child: ListView.builder(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                itemCount: _sugerencias.length,
                                itemBuilder: (context, index) {
                                  final clase = _sugerencias[index];
                                  return SizedBox(
                                    width: 320,
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 14),
                                      child: HomeNearbyClassCard(
                                        clase: clase,
                                        onTap: () => context.push(
                                          '/clase/${clase['id']}',
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                        SliverToBoxAdapter(
                          child: TituloSeccion(
                            'CLASES ESTA SEMANA',
                            accion: 'Explorar',
                            onAccion: () => context.go('/explorar'),
                            // Iba siempre pegado, porque arriba estaba el
                            // carrusel de estudios con su padding de abajo.
                            // Ahora ese carrusel sólo existe con permiso de
                            // ubicación, y lo único que puede quedar en el
                            // medio es "PARA VOS ✨": sin ninguno de los dos
                            // el título quedaba contra los chips
                            // (13/10/2026).
                            separar:
                                !_locationState.granted && _sugerencias.isEmpty,
                          ),
                        ),
                        // Antes: `SizedBox.shrink()`. La sección desaparecía
                        // mientras cargaba y reaparecía de golpe. Ahora deja la
                        // silueta de lo que viene y nada salta de lugar.
                        if (_loading)
                          SliverToBoxAdapter(
                            child: AuraSkeletonCarrusel(
                              alto: altoCarruselVidriera,
                              altoFoto: 320 / proporcionFotoVidriera,
                            ),
                          )
                        else if (clasesEstaSemana.isEmpty)
                          const SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
                              child: Text(
                                'No encontramos clases para esta semana en esta categoría.',
                                style: TextStyle(
                                  color: AppColors.grey,
                                  height: 1.5,
                                ),
                              ),
                            ),
                          )
                        // 17/9/2026: en pantalla ancha es GRILLA, en el
                        // celular sigue siendo carrusel.
                        //
                        // El carrusel de una fila era la sección que más
                        // desaprovechaba la compu: una tira de 320 px de alto
                        // contra 1400 clases futuras en el catálogo. En el
                        // celular, en cambio, deslizar de costado es lo
                        // natural y una grilla acá empujaría todo lo de abajo.
                        else if (columnas >= 3)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                            sliver: SliverGrid(
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: columnas,
                                    crossAxisSpacing: gapGrilla,
                                    mainAxisSpacing: gapGrilla,
                                    mainAxisExtent: altoCardVidriera(
                                      anchoCelda(anchoCaja - 40, columnas),
                                      unaColumna: columnas == 1,
                                    ),
                                  ),
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final clase = clasesEstaSemana[index];
                                  return HomeNearbyClassCard(
                                    clase: clase,
                                    proporcionFoto: columnas == 1
                                        ? proporcionFotoVidrieraAngosta
                                        : proporcionFotoVidriera,
                                    onTap: () =>
                                        context.push('/clase/${clase['id']}'),
                                  );
                                },
                                // Dos filas completas de la semana; el resto
                                // vive en "Más clases" y en Explorar.
                                childCount:
                                    clasesEstaSemana.length < columnas * 2
                                    ? clasesEstaSemana.length
                                    : columnas * 2,
                              ),
                            ),
                          )
                        else
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: altoCarruselVidriera,
                              child: ListView.builder(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                itemCount: clasesEstaSemana.length,
                                itemBuilder: (context, index) {
                                  final clase = clasesEstaSemana[index];
                                  return SizedBox(
                                    width: 320,
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 14),
                                      child: HomeNearbyClassCard(
                                        clase: clase,
                                        onTap: () => context.push(
                                          '/clase/${clase['id']}',
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        // ── Experiencias (workshops / eventos próximos) ──────────────
                        if (experienciasFiltradas.isNotEmpty) ...[
                          SliverToBoxAdapter(
                            child: TituloSeccion('EXPERIENCIAS'),
                          ),
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: 340,
                              child: ListView.builder(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                itemCount: experienciasFiltradas.length,
                                itemBuilder: (context, index) {
                                  final exp = experienciasFiltradas[index];
                                  return SizedBox(
                                    width: 300,
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 14),
                                      child: _HomeExperienceCard(
                                        clase: exp,
                                        onTap: () =>
                                            context.push('/clase/${exp['id']}'),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                        SliverToBoxAdapter(
                          child: TituloSeccion(
                            'ESTUDIOS',
                            accion: 'Ver todo',
                            onAccion: () => context.go('/explorar'),
                          ),
                        ),
                        if (_loading)
                          const SliverToBoxAdapter(
                            child: AuraSkeletonCarrusel(
                              alto: 204,
                              anchoTarjeta: 220,
                              altoFoto: 100,
                            ),
                          )
                        else if (estudiosFiltrados.isEmpty)
                          const SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
                              child: Text(
                                'No encontramos estudios para esta categoría.',
                                style: TextStyle(
                                  color: AppColors.grey,
                                  height: 1.5,
                                ),
                              ),
                            ),
                          )
                        else
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: 252,
                              child: ListView.builder(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                itemCount: estudiosFiltrados.length,
                                itemBuilder: (context, index) {
                                  final estudio = estudiosFiltrados[index];
                                  return SizedBox(
                                    width: 220,
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 14),
                                      child: _HomeStudyCard(
                                        estudio: estudio,
                                        onTap: () => context.push(
                                          '/estudio/${estudio.id}',
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        SliverToBoxAdapter(
                          child: const TituloSeccion(
                            // "Ver todas" se fue ABAJO, al final de la última
                            // clase: arriba obligaba a subir para tocarlo y
                            // volver a bajar (1/10/2026).
                            'MÁS CLASES',
                          ),
                        ),
                        // Era un spinner suelto en un hueco crema.
                        if (_loading)
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AuraEspacio.margen,
                            ),
                            sliver: SliverToBoxAdapter(
                              child: Column(
                                children: [
                                  for (var i = 0; i < 2; i++)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: AuraEspacio.m,
                                      ),
                                      child: AuraSkeletonTarjetaVidriera(
                                        ancho: double.infinity,
                                        altoFoto: 160,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          )
                        else if (vidriera.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                12,
                                20,
                                20,
                              ),
                              child: Center(
                                child: Text(
                                  'No hay clases para esta categoría cerca tuyo.\nProbá con otra opción.',
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        color: AppColors.grey,
                                        height: 1.6,
                                      ),
                                ),
                              ),
                            ),
                          )
                        else
                          // Grilla de 1, 2 o 3 columnas según el ancho. Antes era una
                          // lista de una sola columna a cualquier ancho: es la que
                          // estiraba la tarjeta de lado a lado en desktop.
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                            sliver: SliverGrid(
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: columnas,
                                    crossAxisSpacing: gapGrilla,
                                    mainAxisSpacing: gapGrilla,
                                    // Alto explícito en vez de proporción: así
                                    // todas las tarjetas miden exactamente lo
                                    // mismo y los pies quedan alineados. Es la
                                    // foto 16:9 de esta columna más el texto.
                                    mainAxisExtent: altoCardVidriera(
                                      anchoCelda(anchoCaja - 40, columnas),
                                      unaColumna: columnas == 1,
                                    ),
                                  ),
                              delegate: SliverChildBuilderDelegate((
                                context,
                                index,
                              ) {
                                final clase = vidriera[index];
                                return HomeNearbyClassCard(
                                  clase: clase,
                                  proporcionFoto: columnas == 1
                                      ? proporcionFotoVidrieraAngosta
                                      : proporcionFotoVidriera,
                                  onTap: () =>
                                      context.push('/clase/${clase['id']}'),
                                );
                              }, childCount: vidriera.length),
                            ),
                          ),
                        // "Ver más clases" al final: suma de a
                        // kMasClasesPorToque. Cuando ya no quedan, el botón
                        // lleva a Explorar, que es donde está el catálogo
                        // entero con filtros.
                        if (!_loading && vidriera.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                            sliver: SliverToBoxAdapter(
                              child: SizedBox(
                                height: 48,
                                child: OutlinedButton(
                                  onPressed:
                                      vidriera.length <
                                          candidatasVidriera.length
                                      ? () => setState(
                                          () => _clasesExtra +=
                                              kMasClasesPorToque,
                                        )
                                      : () => context.go('/explorar'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppColors.primary,
                                    side: const BorderSide(
                                      color: AppColors.primary,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AuraRadio.boton,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    vidriera.length < candidatasVidriera.length
                                        ? 'Ver más clases'
                                        : 'Ver todas en Explorar',
                                  ),
                                ),
                              ),
                            ),
                          ),
                        const SliverToBoxAdapter(child: SizedBox(height: 28)),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  String _initial(String? nombre) {
    if (nombre == null) return 'A';
    final limpio = nombre.trim();
    if (limpio.isEmpty) return 'A';
    return limpio.substring(0, 1).toUpperCase();
  }
}

// ─── Próxima reserva / Tu QR de hoy ───────────────────────────────────────────

class _ProximaReservaCard extends StatelessWidget {
  final Map<String, dynamic> reserva;
  final VoidCallback onVerQr;
  const _ProximaReservaCard({required this.reserva, required this.onVerQr});

  @override
  Widget build(BuildContext context) {
    final clase = reserva['clases'] as Map<String, dynamic>?;
    final estudio = clase?['estudios'] as Map<String, dynamic>?;
    final nombre = clase?['nombre']?.toString() ?? 'Tu clase';
    final estudioNombre = estudio?['nombre']?.toString() ?? '';
    final fecha = DateTime.tryParse(clase?['fecha']?.toString() ?? '');
    final cuando = fecha != null ? _cuando(fecha) : '';

    return GestureDetector(
      onTap: onVerQr,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.primary,
          borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(AuraRadio.boton),
              ),
              child: const Icon(
                Icons.qr_code_2_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Tu próxima clase',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: AuraTipo.secundario,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    nombre,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: AuraTipo.titulo,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (cuando.isNotEmpty) cuando,
                      if (estudioNombre.isNotEmpty) estudioNombre,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: AuraTipo.secundario,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              children: const [
                Icon(Icons.chevron_right_rounded, color: Colors.white),
                Text(
                  'Ver QR',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: AuraTipo.secundario,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _cuando(DateTime fecha) {
    const argOffset = Duration(hours: -3);
    final ahora = DateTime.now().toUtc().add(argOffset);
    final hoy = DateTime(ahora.year, ahora.month, ahora.day);
    final dia = DateTime(fecha.year, fecha.month, fecha.day);
    final diff = dia.difference(hoy).inDays;
    final hh = fecha.hour.toString().padLeft(2, '0');
    final mm = fecha.minute.toString().padLeft(2, '0');
    if (diff == 0) return 'Hoy $hh:$mm';
    if (diff == 1) return 'Mañana $hh:$mm';
    return '${fecha.day}/${fecha.month} $hh:$mm';
  }
}

// ─── Credits expiry banner ────────────────────────────────────────────────────

class _CreditosExpiryBanner extends StatelessWidget {
  final int dias;
  final int creditos;
  final VoidCallback onDismiss;
  final VoidCallback onExplorar;

  const _CreditosExpiryBanner({
    required this.dias,
    required this.creditos,
    required this.onDismiss,
    required this.onExplorar,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFDF0E8),
        borderRadius: BorderRadius.circular(AuraRadio.boton),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const Icon(
            Icons.access_time_rounded,
            color: Color(0xFFE8763A),
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  dias == 0
                      ? 'Tus créditos vencen hoy'
                      : 'Tus créditos vencen en $dias ${dias == 1 ? 'día' : 'días'}',
                  style: const TextStyle(
                    color: Color(0xFF1A1A1A),
                    fontSize: AuraTipo.cuerpo,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Tenés $creditos crédito${creditos != 1 ? 's' : ''} disponibles — reservá algo',
                  style: const TextStyle(
                    color: Color(0xFF8F877F),
                    fontSize: AuraTipo.secundario,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: onExplorar,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE8763A),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: const Size(0, 0),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AuraRadio.chip),
              ),
              elevation: 0,
              textStyle: const TextStyle(
                fontSize: AuraTipo.secundario,
                fontWeight: FontWeight.w600,
              ),
            ),
            child: const Text('Explorar'),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: onDismiss,
            child: const Padding(
              padding: EdgeInsets.all(4),
              child: Icon(
                Icons.close_rounded,
                color: Color(0xFF8F877F),
                size: 18,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Plan card ────────────────────────────────────────────────────────────────

/// Reemplaza a [_PlanCard] cuando no hay sesión: en el lugar donde el usuario
/// logueado ve sus créditos, el invitado ve la invitación a crear cuenta.
/// Mismo formato (negra, radius 24, padding 22) para que el home no se
/// desarme visualmente.
class _InvitadoCard extends StatelessWidget {
  final VoidCallback onCrearCuenta;
  final VoidCallback onIngresar;

  const _InvitadoCard({required this.onCrearCuenta, required this.onIngresar});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.black,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Estás explorando como invitada',
            style: TextStyle(
              color: Colors.white70,
              fontSize: AuraTipo.secundario,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Creá tu cuenta\ny reservá tu primera clase',
            style: TextStyle(
              color: AppColors.white,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: ElevatedButton(
                    onPressed: onCrearCuenta,
                    child: const Text('Crear cuenta'),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 48,
                child: TextButton(
                  onPressed: onIngresar,
                  child: const Text(
                    'Ingresar',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: AuraTipo.cuerpo,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  final dynamic usuario;

  const _PlanCard({this.usuario});

  @override
  Widget build(BuildContext context) {
    final vencimiento = usuario?.creditosVencimiento as DateTime?;
    final planRaw = (usuario?.plan ?? '').toString().trim();
    final plan = planRaw.isEmpty ? 'Sin plan' : planRaw;

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.black,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${usuario?.creditos ?? 0}',
                      style: const TextStyle(
                        color: AppColors.primary,
                        fontSize: 50,
                        fontWeight: FontWeight.w700,
                        height: 1,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'créditos disponibles',
                      style: TextStyle(color: Colors.white70, fontSize: 15),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      vencimiento != null
                          ? 'Vencen el ${DateFormat('d \'de\' MMMM', 'es').format(vencimiento)}'
                          : plan == 'Sin plan'
                          ? 'Elegí un plan o comprá créditos'
                          : 'Tus créditos se acreditaron correctamente',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  borderRadius: BorderRadius.circular(AuraRadio.pastilla),
                ),
                child: Text(
                  plan,
                  style: const TextStyle(
                    color: AppColors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: AuraTipo.secundario,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: () => context.push('/comprar-creditos'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: AppColors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AuraRadio.boton),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: const Text(
                    '+ Comprar más',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => context.push('/cambiar-plan'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    side: const BorderSide(color: AppColors.primary),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AuraRadio.boton),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: const Text(
                    'Cambiar plan',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─── Notificaciones del estudio ──────────────────────────────────────────────

class _NotificacionesSheet extends StatefulWidget {
  final AvisoAlumnosService service;
  final VoidCallback onLeidas;

  const _NotificacionesSheet({required this.service, required this.onLeidas});

  @override
  State<_NotificacionesSheet> createState() => _NotificacionesSheetState();
}

class _NotificacionesSheetState extends State<_NotificacionesSheet> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    final items = await widget.service.getNotificaciones();
    await widget.service.marcarTodasLeidas();
    widget.onLeidas();
    if (mounted)
      setState(() {
        _items = items;
        _loading = false;
      });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 42,
              height: 5,
              decoration: BoxDecoration(
                color: const Color(0xFFE0DBD6),
                borderRadius: BorderRadius.circular(AuraRadio.pastilla),
              ),
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Notificaciones',
            style: TextStyle(
              color: AppColors.black,
              fontSize: AuraTipo.titulo,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            )
          else if (_items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(
                  'Sin notificaciones',
                  style: TextStyle(color: Color(0xFF8F877F)),
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.5,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _items.length,
                separatorBuilder: (_, __) =>
                    const Divider(height: 1, color: Color(0xFFF0EDE9)),
                itemBuilder: (_, i) {
                  final item = _items[i];
                  final titulo = item['titulo']?.toString() ?? '';
                  final mensaje = item['mensaje']?.toString() ?? '';
                  final leida = item['leida'] == true;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          margin: const EdgeInsets.only(top: 5, right: 10),
                          decoration: BoxDecoration(
                            color: leida
                                ? Colors.transparent
                                : AppColors.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (titulo.isNotEmpty)
                                Text(
                                  titulo,
                                  style: const TextStyle(
                                    color: AppColors.black,
                                    fontSize: AuraTipo.cuerpo,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              const SizedBox(height: 2),
                              Text(
                                mensaje,
                                style: const TextStyle(
                                  color: Color(0xFF5F5953),
                                  fontSize: AuraTipo.secundario,
                                  height: 1.45,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

// ─── Estado: usuario nuevo (nunca compró) ─────────────────────────────────────

class _NuevoUsuarioCard extends StatelessWidget {
  final VoidCallback onVerPacks;

  const _NuevoUsuarioCard({required this.onVerPacks});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A1A),
        borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const Icon(Icons.star_rounded, color: Color(0xFFE8763A), size: 40),
          const SizedBox(height: 12),
          const Text(
            'Bienvenida a Aura. 🧡',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFFF7F5F2),
              fontSize: AuraTipo.titulo,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Comprá tu primer pack y empezá a reservar pilates, yoga, cerámica y más en Buenos Aires.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFF8F877F),
              fontSize: AuraTipo.secundario,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              onPressed: onVerPacks,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFE8763A),
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AuraRadio.boton),
                ),
                textStyle: const TextStyle(
                  fontSize: AuraTipo.cuerpo,
                  fontWeight: FontWeight.w700,
                ),
              ),
              child: const Text('Ver packs de créditos'),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Estado: se acabaron los créditos ────────────────────────────────────────

class _SinCreditosCard extends StatelessWidget {
  final VoidCallback onComprar;
  final VoidCallback onVerReservas;

  const _SinCreditosCard({
    required this.onComprar,
    required this.onVerReservas,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A1A),
        borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const Icon(
            Icons.account_balance_wallet_rounded,
            color: Color(0xFFE8763A),
            size: 40,
          ),
          const SizedBox(height: 12),
          const Text(
            'Te quedaste sin créditos',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFFF7F5F2),
              fontSize: AuraTipo.titulo,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Recargá para seguir reservando tus clases favoritas.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFF8F877F),
              fontSize: AuraTipo.secundario,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              onPressed: onComprar,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFE8763A),
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AuraRadio.boton),
                ),
                textStyle: const TextStyle(
                  fontSize: AuraTipo.cuerpo,
                  fontWeight: FontWeight.w700,
                ),
              ),
              child: const Text('Comprar créditos'),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton(
              onPressed: onVerReservas,
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFF7F5F2),
                side: const BorderSide(color: Color(0xFFF7F5F2), width: 1.5),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AuraRadio.boton),
                ),
                textStyle: const TextStyle(
                  fontSize: AuraTipo.cuerpo,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('Ver mis reservas futuras'),
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback? onTap;

  const _CategoryChip({required this.label, this.active = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: active ? AppColors.black : AppColors.white,
          borderRadius: BorderRadius.circular(AuraRadio.pastilla),
          border: active
              ? null
              : Border.all(color: AppColors.grey.withValues(alpha: 0.18)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? AppColors.white : AppColors.grey,
            fontSize: AuraTipo.cuerpo,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class HomeNearbyClassCard extends StatelessWidget {
  final Map<String, dynamic> clase;
  final VoidCallback onTap;

  /// Proporción de la foto. El Inicio en UNA columna la pide más apaisada
  /// para que la tarjeta no mida 345 px: la celda y la foto tienen que usar
  /// el MISMO número, si no la tarjeta se recorta (1/10/2026).
  final double proporcionFoto;

  const HomeNearbyClassCard({
    super.key,
    required this.clase,
    required this.onTap,
    this.proporcionFoto = proporcionFotoVidriera,
  });

  @override
  Widget build(BuildContext context) {
    final estudio = clase['estudios'] as Map<String, dynamic>?;
    final fecha = clase['fecha'] != null
        ? DateTime.tryParse(clase['fecha'].toString())
        : null;
    final categoria = categoriaDeClase(clase);
    final imageUrl = (clase['imagen_url'] ?? estudio?['foto_url'])?.toString();
    final lugaresDisponibles = (clase['lugares_disponibles'] as num?) ?? 0;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
        child: Ink(
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
            border: Border.all(color: AppColors.warmBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AuraRadio.tarjeta),
                ),
                // PROPORCIÓN, no alto fijo: así la foto no puede volver a
                // aplanarse por más ancha que quede la tarjeta. Con alto fijo
                // 132, en un monitor de 1920 la lista vertical la dejaba de
                // 1900 × 132 (14:1) y hasta en el carrusel de 320 daba 2,4:1.
                child: AspectRatio(
                  aspectRatio: proporcionFoto,
                  child: _HomeClassImage(imageUrl: imageUrl),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (categoria.isNotEmpty)
                            Text(
                              categoria.toUpperCase(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.primary,
                                fontSize: AuraTipo.etiqueta,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.5,
                              ),
                            ),
                          if (categoria.isNotEmpty) const SizedBox(height: 4),
                          Text(
                            (clase['nombre'] ?? 'Clase').toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: AuraTipo.cuerpo,
                              fontWeight: FontWeight.w700,
                              color: AppColors.black,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '${estudio?['nombre'] ?? 'Estudio'} · ${lugaresDisponibles.toInt()} lugares',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              // Era AppColors.grey: 3,2:1, no alcanzaba.
                              color: AppColors.textoSecundario,
                              fontSize: AuraTipo.secundario,
                              height: 1.35,
                            ),
                          ),
                          if (fecha != null) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                const Icon(
                                  Icons.access_time_rounded,
                                  size: 14,
                                  color: AppColors.grey,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    '${DateFormat('EEE d MMM', 'es').format(fecha)} · ${DateFormat('HH:mm').format(fecha)} hs',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppColors.textoSuave,
                                      fontSize: AuraTipo.secundario,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(AuraRadio.pastilla),
                      ),
                      child: Text(
                        '${clase['creditos'] ?? 0} cr',
                        style: const TextStyle(
                          color: AppColors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Card grande para la sección "Experiencias" (workshops / eventos).
/// Imagen más alta, badge "EVENTO" naranja y organizadores clickeables.
class _HomeExperienceCard extends StatelessWidget {
  final Map<String, dynamic> clase;
  final VoidCallback onTap;

  const _HomeExperienceCard({required this.clase, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final estudio = clase['estudios'] as Map<String, dynamic>?;
    final fecha = clase['fecha'] != null
        ? DateTime.tryParse(clase['fecha'].toString())
        : null;
    final imageUrl = (clase['imagen_url'] ?? estudio?['foto_url'])?.toString();
    final organizadores = (clase['organizadores'] as List?) ?? const [];

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
        child: Ink(
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
            border: Border.all(color: AppColors.warmBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(AuraRadio.tarjeta),
                    ),
                    child: SizedBox(
                      height: 180,
                      width: double.infinity,
                      child: _HomeClassImage(imageUrl: imageUrl),
                    ),
                  ),
                  Positioned(
                    top: 12,
                    left: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(AuraRadio.chip),
                      ),
                      child: const Text(
                        'EVENTO',
                        style: TextStyle(
                          color: AppColors.white,
                          fontSize: AuraTipo.etiqueta,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            (clase['nombre'] ?? 'Evento').toString(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: AuraTipo.titulo,
                              fontWeight: FontWeight.w700,
                              color: AppColors.black,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(
                              AuraRadio.pastilla,
                            ),
                          ),
                          child: Text(
                            '${clase['creditos'] ?? 0} cr',
                            style: const TextStyle(
                              color: AppColors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      estudio?['nombre']?.toString() ?? 'Estudio',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.grey,
                        fontSize: AuraTipo.secundario,
                      ),
                    ),
                    if (organizadores.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      OrganizadoresLinks(organizadores: organizadores),
                    ],
                    if (fecha != null) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          const Icon(
                            Icons.access_time_rounded,
                            size: 14,
                            color: AppColors.grey,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              '${DateFormat('EEE d MMM', 'es').format(fecha)} · ${DateFormat('HH:mm').format(fecha)} hs',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.grey,
                                fontSize: AuraTipo.secundario,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HomeClassImage extends StatelessWidget {
  final String? imageUrl;

  const _HomeClassImage({this.imageUrl});

  @override
  Widget build(BuildContext context) {
    // 900 px de descarga para un hueco de hasta 390 (3 columnas dentro de
    // 1200): alcanza para que se vea nítida en pantallas retina sin bajarse
    // los megas del original.
    return FotoRed(url: imageUrl, ancho: 900, fallback: _fallback());
  }

  Widget _fallback() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFD6B17D), Color(0xFFEEDFCB)],
        ),
      ),
    );
  }
}

class _HomeStudyCard extends StatelessWidget {
  final Estudio estudio;
  final VoidCallback onTap;

  const _HomeStudyCard({required this.estudio, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
        child: Ink(
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
            border: Border.all(color: AppColors.warmBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AuraRadio.tarjeta),
                ),
                child: SizedBox(
                  height: 100,
                  width: double.infinity,
                  child: _HomeClassImage(imageUrl: estudio.fotoUrl),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (estudio.categorias.isNotEmpty)
                        Text(
                          estudio.categoriasLabel.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.primary,
                            fontSize: AuraTipo.etiqueta,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                          ),
                        ),
                      if (estudio.categorias.isNotEmpty)
                        const SizedBox(height: 4),
                      Text(
                        estudio.nombre,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: AuraTipo.cuerpo,
                          fontWeight: FontWeight.w700,
                          color: AppColors.black,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Icon(
                            Icons.star_rounded,
                            size: 15,
                            color: Color(0xFFF5A623),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            estudio.rating != null && estudio.rating! > 0
                                ? estudio.rating!.toStringAsFixed(1)
                                : 'Nuevo',
                            style: const TextStyle(
                              color: AppColors.black,
                              fontSize: AuraTipo.secundario,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        estudio.barrio?.isNotEmpty == true
                            ? estudio.barrio!
                            : 'Estudio en Aura',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.grey,
                          fontSize: AuraTipo.secundario,
                        ),
                      ),
                      if ((estudio.direccion ?? '').isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          estudio.direccion!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.textoSecundario,
                            fontSize: AuraTipo.secundario,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyNearbyCard extends StatelessWidget {
  const _EmptyNearbyCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
        border: Border.all(color: AppColors.warmBorder),
      ),
      child: const Text(
        'Todavía no pudimos estimar estudios cercanos con esta categoría. Probá explorar todo desde el mapa.',
        style: TextStyle(
          color: AppColors.grey,
          fontSize: AuraTipo.secundario,
          height: 1.45,
        ),
      ),
    );
  }
}

class _NearbyStudyCard extends StatelessWidget {
  final Estudio estudio;
  final String distanceLabel;
  final VoidCallback onTap;

  const _NearbyStudyCard({
    required this.estudio,
    required this.distanceLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final ratingLabel = estudio.rating != null && estudio.rating! > 0
        ? estudio.rating!.toStringAsFixed(1)
        : 'Nuevo';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
        child: Ink(
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AuraRadio.tarjeta),
            border: Border.all(color: AppColors.warmBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AuraRadio.tarjeta),
                ),
                child: SizedBox(
                  height: 96,
                  width: double.infinity,
                  child: _HomeClassImage(imageUrl: estudio.fotoUrl),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        distanceLabel,
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontSize: AuraTipo.etiqueta,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        estudio.nombre,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: AuraTipo.cuerpo,
                          fontWeight: FontWeight.w700,
                          color: AppColors.black,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Icon(
                            Icons.star_rounded,
                            size: 15,
                            color: Color(0xFFF5A623),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            ratingLabel,
                            style: const TextStyle(
                              color: AppColors.black,
                              fontSize: AuraTipo.secundario,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        estudio.barrio?.isNotEmpty == true
                            ? estudio.barrio!
                            : estudio.categoria,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.grey,
                          fontSize: AuraTipo.secundario,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Card estudio asociado ─────────────────────────────────────────────────────

class _EstudioAsociadoCard extends StatelessWidget {
  final Estudio estudio;
  final VoidCallback onTap;
  final VoidCallback onVerClases;

  const _EstudioAsociadoCard({
    required this.estudio,
    required this.onTap,
    required this.onVerClases,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 160,
        decoration: BoxDecoration(
          color: AppColors.black,
          borderRadius: BorderRadius.circular(24),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Foto del estudio con overlay oscuro
            if (estudio.fotoUrl != null && estudio.fotoUrl!.isNotEmpty)
              Opacity(
                opacity: 0.35,
                child: FotoRed(
                  url: estudio.fotoUrl,
                  ancho: 800,
                  fallback: const SizedBox.shrink(),
                ),
              ),

            // Contenido
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Badge naranja
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(AuraRadio.pastilla),
                    ),
                    child: const Text(
                      'Tu estudio',
                      style: TextStyle(
                        color: AppColors.white,
                        fontSize: AuraTipo.etiqueta,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // Nombre del estudio
                  Text(
                    estudio.nombre,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (estudio.barrio != null && estudio.barrio!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      estudio.barrio!,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: AuraTipo.secundario,
                      ),
                    ),
                  ],
                  const Spacer(),
                  // Botón "Ver clases"
                  GestureDetector(
                    onTap: onVerClases,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF7F5F2), // crema
                        borderRadius: BorderRadius.circular(AuraRadio.pastilla),
                      ),
                      child: const Text(
                        'Ver clases',
                        style: TextStyle(
                          color: AppColors.black,
                          fontSize: AuraTipo.secundario,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// El encabezado de una sección del Inicio: la etiqueta y, si corresponde, el
/// link de la derecha.
///
/// Existe para que las seis secciones no sigan cada una con su propio padding
/// (había 22, 24, 26 y 0 de arriba) ni su propio estilo. Ahora salen todas de
/// los mismos tokens (4/9/2026).

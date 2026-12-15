import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../providers/auth_provider.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../utils/date_format.dart';
import '../utils/seguimiento.dart';
import '../widgets/ui/ui.dart';

/// Seguimiento de proyectos: KPIs, Gantt (plan vs. real) y lista de alertas.
///
/// Fechas planificadas: `GP_Tarea.fecha_inicio / fecha_fin / avance`.
/// Fechas reales: `GP_HistorialEstado` (primer en_progreso, último hecho).
class SeguimientoPage extends StatefulWidget {
  const SeguimientoPage({super.key});

  @override
  State<SeguimientoPage> createState() => _SeguimientoPageState();
}

enum _Zoom { dias, semanas, meses }

extension on _Zoom {
  double get anchoDia {
    switch (this) {
      case _Zoom.dias:
        return 30;
      case _Zoom.semanas:
        return 12;
      case _Zoom.meses:
        return 4;
    }
  }

  String get label {
    switch (this) {
      case _Zoom.dias:
        return 'Días';
      case _Zoom.semanas:
        return 'Semanas';
      case _Zoom.meses:
        return 'Meses';
    }
  }
}

Color colorPlazo(EstadoPlazo p) {
  switch (p) {
    case EstadoPlazo.atrasada:
      return AppColors.danger;
    case EstadoPlazo.porVencer:
    case EstadoPlazo.noInicia:
      return AppColors.warning;
    case EstadoPlazo.aTiempo:
      return AppColors.brand600;
    case EstadoPlazo.completaATiempo:
      return AppColors.success;
    case EstadoPlazo.completaTarde:
      return AppColors.purple;
    case EstadoPlazo.sinPlan:
      return AppColors.slate500;
  }
}

Color colorSalud(SaludProyecto s) {
  switch (s) {
    case SaludProyecto.atrasado:
      return AppColors.danger;
    case SaludProyecto.enRiesgo:
      return AppColors.warning;
    case SaludProyecto.aTiempo:
      return AppColors.success;
    case SaludProyecto.sinPlan:
    case SaludProyecto.cerrado:
      return AppColors.slate500;
  }
}

class _SeguimientoPageState extends State<SeguimientoPage> {
  bool _loading = true;
  String? _error;
  List<ProyectoSeguimiento> _data = const [];
  late DateTime _hoy;

  // Filtros
  String? _area;
  String? _responsable;
  bool _soloAlertas = false;
  bool _incluirCerrados = false;
  _Zoom _zoom = _Zoom.semanas;
  final Set<int> _plegados = {};

  final ScrollController _hCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _hCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<AuthProvider>().api;
      final results = await Future.wait<Object>([
        api.fetchProyectosTodos(),
        api.fetchTareas(),
        api.fetchHistorialPorTipo('tarea'),
      ]);
      final now = DateTime.now();
      _hoy = DateTime(now.year, now.month, now.day);
      final data = armarSeguimiento(
        proyectos: results[0] as List<Proyecto>,
        tareas: results[1] as List<Tarea>,
        historialTareas: results[2] as List<HistorialEstado>,
        hoy: _hoy,
      );
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
      _irAHoy();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  // ── Filtros ────────────────────────────────────────────────────────────

  bool _pasaTarea(TareaSeguimiento t) {
    if (_responsable != null &&
        (t.tarea.asignadoANombre ?? 'Sin asignar') != _responsable) {
      return false;
    }
    if (_soloAlertas && !t.conAlerta) return false;
    return true;
  }

  /// Proyectos visibles con sus tareas ya filtradas.
  List<(ProyectoSeguimiento, List<TareaSeguimiento>)> get _visibles {
    final out = <(ProyectoSeguimiento, List<TareaSeguimiento>)>[];
    for (final p in _data) {
      if (!_incluirCerrados && p.cerrado) continue;
      if (_area != null && (p.proyecto.areaNombre ?? 'Sin área') != _area) {
        continue;
      }
      final ts = p.tareas.where(_pasaTarea).toList();
      final filtraTareas = _responsable != null || _soloAlertas;
      if (filtraTareas && ts.isEmpty) {
        // Con "solo alertas" igual mostramos proyectos atrasados o sin plan.
        final alertaProyecto = _soloAlertas &&
            _responsable == null &&
            (p.objetivoVencido || p.salud == SaludProyecto.sinPlan);
        if (!alertaProyecto) continue;
      }
      out.add((p, ts));
    }
    return out;
  }

  List<String> get _areas {
    final s = <String>{
      for (final p in _data) p.proyecto.areaNombre ?? 'Sin área',
    }.toList()
      ..sort();
    return s;
  }

  List<String> get _responsables {
    final s = <String>{
      for (final p in _data)
        for (final t in p.tareas) t.tarea.asignadoANombre ?? 'Sin asignar',
    }.toList()
      ..sort();
    return s;
  }

  // ── Rango de fechas del Gantt ─────────────────────────────────────────

  (DateTime, DateTime) _rango(
    List<(ProyectoSeguimiento, List<TareaSeguimiento>)> filas,
  ) {
    DateTime? ini;
    DateTime? fin;
    for (final (p, _) in filas) {
      if (p.inicio != null && (ini == null || p.inicio!.isBefore(ini))) {
        ini = p.inicio;
      }
      if (p.fin != null && (fin == null || p.fin!.isAfter(fin))) fin = p.fin;
    }
    ini ??= _hoy.subtract(const Duration(days: 30));
    fin ??= _hoy.add(const Duration(days: 30));
    if (_hoy.isBefore(ini)) ini = _hoy;
    if (_hoy.isAfter(fin)) fin = _hoy;
    // Margen y arranque en lunes / día 1 según el zoom.
    var a = ini.subtract(const Duration(days: 7));
    var b = fin.add(const Duration(days: 14));
    if (_zoom == _Zoom.meses) {
      a = DateTime(a.year, a.month, 1);
      b = DateTime(b.year, b.month + 1, 0);
    } else {
      a = a.subtract(Duration(days: a.weekday - 1));
    }
    return (a, b);
  }

  void _irAHoy() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_hCtrl.hasClients) return;
      final (inicio, _) = _rango(_visibles);
      final x = diasEntre(inicio, _hoy) * _zoom.anchoDia;
      final destino = (x - 160).clamp(0.0, _hCtrl.position.maxScrollExtent);
      _hCtrl.jumpTo(destino.toDouble());
    });
  }

  // ── Build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _loading
          ? const AppSkeletonList(count: 5)
          : _error != null
              ? ListView(
                  children: [
                    AppEmptyState(
                      message: _error!,
                      icon: Icons.error_outline,
                      action: OutlinedButton(
                        onPressed: _load,
                        child: const Text('Reintentar'),
                      ),
                    ),
                  ],
                )
              : RefreshIndicator(onRefresh: _load, child: _buildContenido()),
    );
  }

  Widget _buildContenido() {
    final visibles = _visibles;
    final todasVisibles = [for (final (_, ts) in visibles) ...ts];
    final wide = MediaQuery.sizeOf(context).width >= 1100;

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 88),
      children: [
        SectionHeader(
          title: 'Seguimiento',
          subtitle: 'Plazos, avance y alertas de los proyectos',
          action: IconButton(
            tooltip: 'Actualizar',
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ),
        const SizedBox(height: 14),
        _buildFiltros(),
        const SizedBox(height: 16),
        _Kpis(proyectos: [for (final (p, _) in visibles) p], tareas: todasVisibles),
        const SizedBox(height: 16),
        AppCard(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionHeader(
                title: 'Cronograma',
                subtitle: '${visibles.length} proyectos · ${todasVisibles.length} tareas',
                action: TextButton.icon(
                  onPressed: _irAHoy,
                  icon: const Icon(Icons.today_outlined, size: 16),
                  label: const Text('Hoy'),
                ),
              ),
              const SizedBox(height: 8),
              const _Leyenda(),
              const SizedBox(height: 12),
              if (visibles.isEmpty)
                const AppEmptyState(
                  message: 'No hay proyectos con estos filtros.',
                  icon: Icons.view_timeline_outlined,
                )
              else
                _buildGantt(visibles),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (wide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: _buildAtencion(visibles)),
              const SizedBox(width: 16),
              Expanded(flex: 2, child: _buildCarga(todasVisibles)),
            ],
          )
        else ...[
          _buildAtencion(visibles),
          const SizedBox(height: 16),
          _buildCarga(todasVisibles),
        ],
      ],
    );
  }

  Widget _buildFiltros() {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _Combo(
          icon: Icons.apartment_outlined,
          hint: 'Todas las áreas',
          value: _area,
          items: _areas,
          onChanged: (v) => setState(() => _area = v),
        ),
        _Combo(
          icon: Icons.person_outline,
          hint: 'Todos los responsables',
          value: _responsable,
          items: _responsables,
          onChanged: (v) => setState(() => _responsable = v),
        ),
        FilterChip(
          label: const Text('Solo con alertas'),
          selected: _soloAlertas,
          onSelected: (v) => setState(() => _soloAlertas = v),
          selectedColor: AppColors.brand50,
          checkmarkColor: AppColors.brand600,
        ),
        FilterChip(
          label: const Text('Incluir cerrados'),
          selected: _incluirCerrados,
          onSelected: (v) => setState(() => _incluirCerrados = v),
          selectedColor: AppColors.brand50,
          checkmarkColor: AppColors.brand600,
        ),
        SegmentedButton<_Zoom>(
          showSelectedIcon: false,
          segments: [
            for (final z in _Zoom.values)
              ButtonSegment<_Zoom>(value: z, label: Text(z.label)),
          ],
          selected: {_zoom},
          onSelectionChanged: (s) {
            setState(() => _zoom = s.first);
            _irAHoy();
          },
        ),
      ],
    );
  }

  // ── Gantt ──────────────────────────────────────────────────────────────

  static const double _kLabelW = 290;
  static const double _kRowH = 36;
  static const double _kHeaderH = 44;

  Widget _buildGantt(List<(ProyectoSeguimiento, List<TareaSeguimiento>)> visibles) {
    final (inicio, fin) = _rango(visibles);
    final dw = _zoom.anchoDia;
    final totalDias = diasEntre(inicio, fin) + 1;
    final ancho = totalDias * dw;

    final filas = <_FilaGantt>[];
    for (final (p, ts) in visibles) {
      filas.add(_FilaGantt.proyecto(p, ts.length));
      if (!_plegados.contains(p.proyecto.id)) {
        for (final t in ts) {
          filas.add(_FilaGantt.tarea(t));
        }
      }
    }
    final altoCuerpo = filas.length * _kRowH;
    double x(DateTime d) => diasEntre(inicio, d) * dw;

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.slate200),
        borderRadius: BorderRadius.circular(10),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Columna fija de nombres
          SizedBox(
            width: _kLabelW,
            child: Column(
              children: [
                Container(
                  height: _kHeaderH,
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: const BoxDecoration(
                    color: AppColors.slate50,
                    border: Border(
                      bottom: BorderSide(color: AppColors.slate200),
                      right: BorderSide(color: AppColors.slate200),
                    ),
                  ),
                  child: Text(
                    'Proyecto / tarea',
                    style: AppTypography.textTheme.labelMedium?.copyWith(
                      color: AppColors.slate500,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                for (final f in filas) _buildEtiqueta(f),
              ],
            ),
          ),
          // Línea de tiempo con scroll horizontal
          Expanded(
            child: Scrollbar(
              controller: _hCtrl,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _hCtrl,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: ancho,
                  child: Column(
                    children: [
                      SizedBox(
                        height: _kHeaderH,
                        width: ancho,
                        child: CustomPaint(
                          painter: _CabeceraPainter(
                            inicio: inicio,
                            dias: totalDias,
                            anchoDia: dw,
                            zoom: _zoom,
                            hoy: _hoy,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: altoCuerpo,
                        width: ancho,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _GrillaPainter(
                                  inicio: inicio,
                                  dias: totalDias,
                                  anchoDia: dw,
                                  zoom: _zoom,
                                  filas: filas.length,
                                  altoFila: _kRowH,
                                  filasProyecto: [
                                    for (var i = 0; i < filas.length; i++)
                                      if (filas[i].esProyecto) i,
                                  ],
                                ),
                              ),
                            ),
                            for (var i = 0; i < filas.length; i++)
                              ..._barras(filas[i], i * _kRowH, x, dw),
                            // Línea de hoy
                            Positioned(
                              left: x(_hoy) + dw / 2 - 1,
                              top: 0,
                              bottom: 0,
                              child: IgnorePointer(
                                child: Container(width: 2, color: AppColors.accent),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEtiqueta(_FilaGantt f) {
    if (f.esProyecto) {
      final p = f.proyecto!;
      final plegado = _plegados.contains(p.proyecto.id);
      return InkWell(
        onTap: () => setState(() {
          if (!_plegados.remove(p.proyecto.id)) _plegados.add(p.proyecto.id);
        }),
        child: Container(
          height: _kRowH,
          padding: const EdgeInsets.only(left: 4, right: 8),
          decoration: const BoxDecoration(
            color: AppColors.slate100,
            border: Border(
              bottom: BorderSide(color: AppColors.slate200),
              right: BorderSide(color: AppColors.slate200),
            ),
          ),
          child: Row(
            children: [
              Icon(
                plegado ? Icons.chevron_right_rounded : Icons.expand_more_rounded,
                size: 18,
                color: AppColors.slate500,
              ),
              const SizedBox(width: 2),
              Expanded(
                child: Tooltip(
                  message: p.proyecto.titulo,
                  child: Text(
                    p.proyecto.titulo,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.textTheme.titleSmall?.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.slate900,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _Pill(
                texto: labelSalud(p.salud),
                color: colorSalud(p.salud),
              ),
            ],
          ),
        ),
      );
    }
    final t = f.tarea!;
    return InkWell(
      onTap: () => _mostrarDetalle(t),
      child: Container(
        height: _kRowH,
        padding: const EdgeInsets.only(left: 28, right: 8),
        decoration: const BoxDecoration(
          color: AppColors.white,
          border: Border(
            bottom: BorderSide(color: AppColors.slate100),
            right: BorderSide(color: AppColors.slate200),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: colorPlazo(t.plazo),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.tarea.titulo,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.slate900,
                    ),
                  ),
                  Text(
                    t.tarea.asignadoANombre ?? 'Sin asignar',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10.5, color: AppColors.slate500),
                  ),
                ],
              ),
            ),
            if (t.enEspera)
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Tooltip(
                  message: 'En espera de un tercero',
                  child: Icon(Icons.hourglass_top_rounded, size: 14, color: AppColors.purple),
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _barras(
    _FilaGantt f,
    double top,
    double Function(DateTime) x,
    double dw,
  ) {
    final out = <Widget>[];
    if (f.esProyecto) {
      final p = f.proyecto!;
      if (p.inicio != null && p.fin != null) {
        final left = x(p.inicio!);
        final w = math.max(dw, x(p.fin!) + dw - left);
        final color = colorSalud(p.salud);
        out.add(Positioned(
          left: left,
          top: top + _kRowH / 2 - 5,
          width: w,
          height: 10,
          child: Tooltip(
            message: '${p.proyecto.titulo}\n'
                '${formatDateRange(p.inicio, p.fin)} · avance ${p.avance} %',
            child: Container(
              decoration: BoxDecoration(
                color: AppColors.navy700.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(3),
              ),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: p.avance / 100,
                heightFactor: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
          ),
        ));
      }
      final obj = p.proyecto.fechaObjetivo;
      if (obj != null) {
        out.add(Positioned(
          left: x(obj) + dw / 2 - 7,
          top: top + _kRowH / 2 - 7,
          width: 14,
          height: 14,
          child: Tooltip(
            message: 'Fecha objetivo: ${formatDateShort(obj)}',
            child: Transform.rotate(
              angle: math.pi / 4,
              child: Container(
                decoration: BoxDecoration(
                  color: p.objetivoVencido ? AppColors.danger : AppColors.navy700,
                  border: Border.all(color: AppColors.white, width: 1.5),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ));
      }
      return out;
    }

    final t = f.tarea!;
    final color = colorPlazo(t.plazo);
    final pi = t.planInicio;
    final pf = t.planFin;

    // Barra planificada con relleno de avance
    if (pi != null && pf != null) {
      final left = x(pi);
      final w = math.max(dw, x(pf) + dw - left);
      out.add(Positioned(
        left: left,
        top: top + 7,
        width: w,
        height: 16,
        child: Tooltip(
          message: _tooltipTarea(t),
          child: InkWell(
            onTap: () => _mostrarDetalle(t),
            child: Container(
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.18),
                border: Border.all(color: color.withValues(alpha: 0.6)),
                borderRadius: BorderRadius.circular(4),
              ),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: t.tarea.avanceEfectivo / 100,
                heightFactor: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
          ),
        ),
      ));

      // Tramo de atraso rayado: del fin planificado hasta hoy (o el fin real)
      DateTime? hastaAtraso;
      if (t.plazo == EstadoPlazo.atrasada) hastaAtraso = _hoy;
      if (t.plazo == EstadoPlazo.completaTarde) hastaAtraso = t.finReal;
      if (hastaAtraso != null && hastaAtraso.isAfter(pf)) {
        final l2 = x(pf) + dw;
        final w2 = x(hastaAtraso) + dw - l2;
        if (w2 > 0) {
          out.add(Positioned(
            left: l2,
            top: top + 7,
            width: w2,
            height: 16,
            child: IgnorePointer(
              child: ClipRRect(
                borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                child: CustomPaint(
                  painter: _RayadoPainter(
                    t.plazo == EstadoPlazo.atrasada ? AppColors.danger : AppColors.purple,
                  ),
                ),
              ),
            ),
          ));
        }
      }
    }

    // Ejecución real (historial): línea fina bajo la barra
    final ri = t.inicioReal;
    if (ri != null) {
      final rf = t.finReal ?? _hoy;
      final left = x(ri);
      final w = math.max(dw * 0.6, x(rf) + dw - left);
      out.add(Positioned(
        left: left,
        top: top + 26,
        width: w,
        height: 3,
        child: IgnorePointer(
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.slate700,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ));
    }

    if (pi == null) {
      out.add(Positioned(
        left: x(_hoy) + dw + 6,
        top: top + 9,
        child: InkWell(
          onTap: () => _mostrarDetalle(t),
          child: const _Pill(texto: 'Sin fechas', color: AppColors.slate500),
        ),
      ));
    }
    return out;
  }

  String _tooltipTarea(TareaSeguimiento t) {
    final b = StringBuffer()
      ..writeln(t.tarea.titulo)
      ..writeln('Plan: ${formatDateRange(t.planInicio, t.planFin)}')
      ..write('${labelPlazo(t.plazo)} · avance ${t.tarea.avanceEfectivo} %');
    if (t.diasAtraso > 0) b.write(' · ${t.diasAtraso} d de atraso');
    if (t.enEspera) b.write('\nEn espera de un tercero');
    return b.toString();
  }

  // ── Requiere atención ─────────────────────────────────────────────────

  Widget _buildAtencion(List<(ProyectoSeguimiento, List<TareaSeguimiento>)> visibles) {
    final items = <_ItemAtencion>[];
    for (final (p, ts) in visibles) {
      if (p.objetivoVencido) {
        items.add(_ItemAtencion(
          prioridad: 0,
          dias: diasEntre(p.proyecto.fechaObjetivo!, _hoy),
          icono: Icons.flag_outlined,
          color: AppColors.danger,
          titulo: p.proyecto.titulo,
          detalle: 'Proyecto pasó su fecha objetivo '
              '(${formatDateShort(p.proyecto.fechaObjetivo)})',
          onTap: () => context.go('/proyectos/${p.proyecto.id}'),
        ));
      }
      if (p.salud == SaludProyecto.sinPlan) {
        items.add(_ItemAtencion(
          prioridad: 4,
          dias: 0,
          icono: Icons.event_busy_outlined,
          color: AppColors.slate500,
          titulo: p.proyecto.titulo,
          detalle: p.tareas.isEmpty
              ? 'Proyecto sin tareas ni fechas'
              : 'Ninguna tarea tiene fecha fin',
          onTap: () => context.go('/proyectos/${p.proyecto.id}?tab=tareas'),
        ));
      }
      for (final t in ts) {
        final proyecto = p.proyecto.titulo;
        if (t.plazo == EstadoPlazo.atrasada) {
          items.add(_ItemAtencion(
            prioridad: 1,
            dias: t.diasAtraso,
            icono: Icons.warning_amber_rounded,
            color: AppColors.danger,
            titulo: t.tarea.titulo,
            detalle: '$proyecto · ${t.diasAtraso} d de atraso',
            onTap: () => _mostrarDetalle(t),
          ));
        } else if (t.plazo == EstadoPlazo.porVencer) {
          items.add(_ItemAtencion(
            prioridad: 3,
            dias: -t.diasRestantes,
            icono: Icons.schedule_rounded,
            color: AppColors.warning,
            titulo: t.tarea.titulo,
            detalle: t.diasRestantes == 0
                ? '$proyecto · vence hoy'
                : '$proyecto · vence en ${t.diasRestantes} d',
            onTap: () => _mostrarDetalle(t),
          ));
        } else if (t.plazo == EstadoPlazo.noInicia) {
          items.add(_ItemAtencion(
            prioridad: 3,
            dias: 0,
            icono: Icons.play_disabled_outlined,
            color: AppColors.warning,
            titulo: t.tarea.titulo,
            detalle: '$proyecto · debía iniciar el '
                '${formatDateDayMonth(t.tarea.fechaInicio!)} y sigue pendiente',
            onTap: () => _mostrarDetalle(t),
          ));
        }
        if (t.enEspera) {
          final quienes = t.tarea.esperando
              .where((e) => !e.cumplido)
              .map((e) => e.nombre)
              .join(', ');
          items.add(_ItemAtencion(
            prioridad: 2,
            dias: 0,
            icono: Icons.hourglass_top_rounded,
            color: AppColors.purple,
            titulo: t.tarea.titulo,
            detalle: '$proyecto · esperando a $quienes',
            onTap: () => _mostrarDetalle(t),
          ));
        }
      }
    }
    items.sort((a, b) {
      final c = a.prioridad.compareTo(b.prioridad);
      return c != 0 ? c : b.dias.compareTo(a.dias);
    });

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: 'Requiere atención',
            subtitle: items.isEmpty ? 'Todo en orden' : '${items.length} alertas',
          ),
          const SizedBox(height: 10),
          if (items.isEmpty)
            Text(
              'No hay atrasos, vencimientos próximos ni tareas en espera.',
              style: AppTypography.textTheme.bodySmall,
            )
          else
            for (final it in items.take(30)) _AtencionTile(item: it),
        ],
      ),
    );
  }

  // ── Carga por responsable ─────────────────────────────────────────────

  Widget _buildCarga(List<TareaSeguimiento> ts) {
    final filas = cargaPorResponsable(ts);
    const header = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      color: AppColors.slate500,
    );
    Widget celda(int n, {Color? color}) => SizedBox(
          width: 58,
          child: Text(
            '$n',
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: n > 0 ? (color ?? AppColors.slate900) : AppColors.slate300,
            ),
          ),
        );

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Carga por responsable',
            subtitle: 'Tareas de los proyectos filtrados',
          ),
          const SizedBox(height: 12),
          Row(
            children: const [
              Expanded(child: Text('Responsable', style: header)),
              SizedBox(width: 58, child: Text('Abiertas', textAlign: TextAlign.right, style: header)),
              SizedBox(width: 58, child: Text('Atraso', textAlign: TextAlign.right, style: header)),
              SizedBox(width: 58, child: Text('Espera', textAlign: TextAlign.right, style: header)),
              SizedBox(width: 64, child: Text('A tiempo', textAlign: TextAlign.right, style: header)),
            ],
          ),
          const Divider(height: 16),
          if (filas.isEmpty)
            Text('Sin tareas.', style: AppTypography.textTheme.bodySmall)
          else
            for (final c in filas)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    AppAvatar(name: c.nombre, size: 24),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        c.nombre,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: AppColors.slate900),
                      ),
                    ),
                    celda(c.abiertas),
                    celda(c.atrasadas, color: AppColors.danger),
                    celda(c.enEspera, color: AppColors.purple),
                    SizedBox(
                      width: 64,
                      child: Text(
                        c.pctATiempo == null ? '—' : '${c.pctATiempo} %',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.pctATiempo == null
                              ? AppColors.slate300
                              : (c.pctATiempo! >= 80 ? AppColors.success : AppColors.warning),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  // ── Detalle de tarea ──────────────────────────────────────────────────

  Future<void> _mostrarDetalle(TareaSeguimiento t) async {
    final color = colorPlazo(t.plazo);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.tarea.titulo, style: AppTypography.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              t.proyecto?.titulo ?? '',
              style: AppTypography.textTheme.bodySmall,
            ),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _Pill(texto: labelPlazo(t.plazo), color: color),
                    _Pill(
                      texto: labelEstado(t.tarea.estado),
                      color: estadoColor(t.tarea.estado),
                    ),
                    if (t.enEspera)
                      const _Pill(texto: 'En espera', color: AppColors.purple),
                  ],
                ),
                const SizedBox(height: 14),
                _Dato('Responsable', t.tarea.asignadoANombre ?? 'Sin asignar'),
                _Dato('Plan', formatDateRange(t.tarea.fechaInicio, t.tarea.fechaFin)),
                _Dato(
                  'Real',
                  t.inicioReal == null
                      ? 'Sin iniciar'
                      : (t.finReal == null
                          ? 'Desde ${formatDateShort(t.inicioReal)} (en curso)'
                          : formatDateRange(t.inicioReal, t.finReal)),
                ),
                if (t.diasAtraso > 0) _Dato('Atraso', '${t.diasAtraso} días'),
                if (t.plazo == EstadoPlazo.porVencer)
                  _Dato('Vence en', '${t.diasRestantes} días'),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const SizedBox(
                      width: 96,
                      child: Text('Avance', style: TextStyle(fontSize: 12, color: AppColors.slate500)),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: t.tarea.avanceEfectivo / 100,
                          minHeight: 8,
                          backgroundColor: AppColors.slate100,
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${t.tarea.avanceEfectivo} %'),
                  ],
                ),
                if (t.tarea.esperando.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text('Esperando a', style: AppTypography.textTheme.labelMedium),
                  const SizedBox(height: 4),
                  for (final e in t.tarea.esperando)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Icon(
                            e.cumplido ? Icons.check_circle_outline : Icons.hourglass_top_rounded,
                            size: 14,
                            color: e.cumplido ? AppColors.success : AppColors.purple,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              e.detalle.isEmpty ? e.nombre : '${e.nombre} — ${e.detalle}',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                const SizedBox(height: 14),
                Text('Historial', style: AppTypography.textTheme.labelMedium),
                const SizedBox(height: 4),
                if (t.historial.isEmpty)
                  Text('Sin cambios registrados.', style: AppTypography.textTheme.bodySmall)
                else
                  for (final h in t.historial)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '${formatDateTimeShort(h.fecha.toLocal())} · '
                        '${h.estadoAnterior.isEmpty ? 'creada' : labelEstado(h.estadoAnterior)}'
                        ' → ${labelEstado(h.estadoNuevo)}'
                        '${h.usuarioNombre == null ? '' : ' · ${h.usuarioNombre}'}',
                        style: const TextStyle(fontSize: 12, color: AppColors.slate700),
                      ),
                    ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cerrar'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.of(ctx).pop();
              context.go('/proyectos/${t.tarea.proyectoId}?tab=tareas');
            },
            icon: const Icon(Icons.view_kanban_outlined, size: 16),
            label: const Text('Abrir tablero'),
          ),
        ],
      ),
    );
  }
}

// ── Widgets auxiliares ───────────────────────────────────────────────────

class _FilaGantt {
  _FilaGantt.proyecto(ProyectoSeguimiento p, this.nTareas)
      : proyecto = p,
        tarea = null;
  _FilaGantt.tarea(TareaSeguimiento t)
      : proyecto = null,
        tarea = t,
        nTareas = 0;

  final ProyectoSeguimiento? proyecto;
  final TareaSeguimiento? tarea;
  final int nTareas;

  bool get esProyecto => proyecto != null;
}

class _Kpis extends StatelessWidget {
  const _Kpis({required this.proyectos, required this.tareas});

  final List<ProyectoSeguimiento> proyectos;
  final List<TareaSeguimiento> tareas;

  @override
  Widget build(BuildContext context) {
    final activos = proyectos
        .where((p) => const {'planificado', 'en_proceso', 'pausado'}.contains(p.proyecto.estado))
        .length;
    final abiertas = tareas.where((t) => t.abierta).length;
    final atrasadas = tareas.where((t) => t.plazo == EstadoPlazo.atrasada).length;
    final porVencer = tareas.where((t) => t.plazo == EstadoPlazo.porVencer).length;
    final espera = tareas.where((t) => t.enEspera).length;
    final ok = tareas.where((t) => t.plazo == EstadoPlazo.completaATiempo).length;
    final tarde = tareas.where((t) => t.plazo == EstadoPlazo.completaTarde).length;
    final pct = ok + tarde == 0 ? null : (ok * 100 / (ok + tarde)).round();

    final kpis = [
      _Kpi('Proyectos activos', '$activos', Icons.folder_open_rounded, AppColors.brand600),
      _Kpi('Tareas abiertas', '$abiertas', Icons.task_alt_rounded, AppColors.info),
      _Kpi('Atrasadas', '$atrasadas', Icons.warning_amber_rounded,
          atrasadas > 0 ? AppColors.danger : AppColors.slate500),
      _Kpi('Vencen en 7 días', '$porVencer', Icons.schedule_rounded,
          porVencer > 0 ? AppColors.warning : AppColors.slate500),
      _Kpi('En espera', '$espera', Icons.hourglass_top_rounded,
          espera > 0 ? AppColors.purple : AppColors.slate500),
      _Kpi('Cerradas a tiempo', pct == null ? '—' : '$pct %', Icons.verified_outlined,
          pct == null ? AppColors.slate500 : (pct >= 80 ? AppColors.success : AppColors.warning)),
    ];

    return LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth >= 1100 ? 6 : (c.maxWidth >= 700 ? 3 : 2);
        const gap = 12.0;
        final w = (c.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [for (final k in kpis) SizedBox(width: w, child: _KpiTile(kpi: k))],
        );
      },
    );
  }
}

class _Kpi {
  const _Kpi(this.label, this.valor, this.icono, this.color);
  final String label;
  final String valor;
  final IconData icono;
  final Color color;
}

class _KpiTile extends StatelessWidget {
  const _KpiTile({required this.kpi});
  final _Kpi kpi;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: kpi.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(kpi.icono, size: 18, color: kpi.color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  kpi.valor,
                  style: AppTypography.textTheme.titleLarge?.copyWith(
                    color: AppColors.slate900,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  kpi.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.textTheme.bodySmall?.copyWith(color: AppColors.slate500),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Combo extends StatelessWidget {
  const _Combo({
    required this.icon,
    required this.hint,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final IconData icon;
  final String hint;
  final String? value;
  final List<String> items;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: AppColors.white,
        border: Border.all(color: AppColors.slate200),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: AppColors.slate500),
          const SizedBox(width: 6),
          DropdownButtonHideUnderline(
            child: DropdownButton<String?>(
              value: items.contains(value) ? value : null,
              hint: Text(hint, style: const TextStyle(fontSize: 13)),
              style: const TextStyle(fontSize: 13, color: AppColors.slate900),
              items: [
                DropdownMenuItem<String?>(value: null, child: Text(hint)),
                for (final i in items) DropdownMenuItem<String?>(value: i, child: Text(i)),
              ],
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.texto, required this.color});
  final String texto;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        texto,
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}

class _Dato extends StatelessWidget {
  const _Dato(this.label, this.valor);
  final String label;
  final String valor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: const TextStyle(fontSize: 12, color: AppColors.slate500)),
          ),
          Expanded(
            child: Text(
              valor,
              style: const TextStyle(fontSize: 13, color: AppColors.slate900, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}

class _Leyenda extends StatelessWidget {
  const _Leyenda();

  @override
  Widget build(BuildContext context) {
    Widget item(Widget muestra, String texto) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            muestra,
            const SizedBox(width: 6),
            Text(texto, style: const TextStyle(fontSize: 11.5, color: AppColors.slate500)),
          ],
        );
    Widget barra(Color c) => Container(
          width: 22,
          height: 10,
          decoration: BoxDecoration(
            color: c.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(3),
          ),
        );
    return Wrap(
      spacing: 16,
      runSpacing: 6,
      children: [
        item(barra(AppColors.brand600), 'A tiempo'),
        item(barra(AppColors.warning), 'Por vencer / no inicia'),
        item(barra(AppColors.danger), 'Atrasada'),
        item(barra(AppColors.success), 'Completada'),
        item(
          SizedBox(
            width: 22,
            height: 10,
            child: CustomPaint(painter: _RayadoPainter(AppColors.danger)),
          ),
          'Días de atraso',
        ),
        item(
          Container(width: 22, height: 3, color: AppColors.slate700),
          'Ejecución real',
        ),
        item(
          Transform.rotate(
            angle: math.pi / 4,
            child: Container(width: 9, height: 9, color: AppColors.navy700),
          ),
          'Fecha objetivo',
        ),
        item(Container(width: 2, height: 12, color: AppColors.accent), 'Hoy'),
      ],
    );
  }
}

class _ItemAtencion {
  _ItemAtencion({
    required this.prioridad,
    required this.dias,
    required this.icono,
    required this.color,
    required this.titulo,
    required this.detalle,
    required this.onTap,
  });

  final int prioridad;
  final int dias;
  final IconData icono;
  final Color color;
  final String titulo;
  final String detalle;
  final VoidCallback onTap;
}

class _AtencionTile extends StatelessWidget {
  const _AtencionTile({required this.item});
  final _ItemAtencion item;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: item.onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: item.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(item.icono, size: 17, color: item.color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.titulo,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.slate900,
                    ),
                  ),
                  Text(
                    item.detalle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, color: AppColors.slate500),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.slate300),
          ],
        ),
      ),
    );
  }
}

// ── Painters ─────────────────────────────────────────────────────────────

const _mesesCortos = [
  'ene', 'feb', 'mar', 'abr', 'may', 'jun',
  'jul', 'ago', 'sep', 'oct', 'nov', 'dic',
];

void _texto(
  Canvas canvas,
  String s,
  Offset o, {
  double size = 10.5,
  Color color = AppColors.slate500,
  FontWeight weight = FontWeight.w500,
  double? maxWidth,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(fontSize: size, color: color, fontWeight: weight),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth ?? double.infinity);
  tp.paint(canvas, o);
}

class _CabeceraPainter extends CustomPainter {
  _CabeceraPainter({
    required this.inicio,
    required this.dias,
    required this.anchoDia,
    required this.zoom,
    required this.hoy,
  });

  final DateTime inicio;
  final int dias;
  final double anchoDia;
  final _Zoom zoom;
  final DateTime hoy;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = AppColors.slate50;
    canvas.drawRect(Offset.zero & size, bg);
    final linea = Paint()
      ..color = AppColors.slate200
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height - 0.5), Offset(size.width, size.height - 0.5), linea);
    canvas.drawLine(const Offset(0, 22), Offset(size.width, 22), linea);

    // Fila superior: meses (o años en zoom meses)
    for (var i = 0; i < dias; i++) {
      final d = inicio.add(Duration(days: i));
      final x = i * anchoDia;
      final esInicioMes = d.day == 1 || i == 0;
      if (zoom == _Zoom.meses) {
        if ((d.month == 1 && d.day == 1) || i == 0) {
          if (i > 0) canvas.drawLine(Offset(x, 0), Offset(x, 22), linea);
          _texto(canvas, '${d.year}', Offset(x + 6, 5), weight: FontWeight.w700, color: AppColors.slate700);
        }
      } else if (esInicioMes) {
        if (i > 0) canvas.drawLine(Offset(x, 0), Offset(x, 22), linea);
        _texto(
          canvas,
          '${_mesesCortos[d.month - 1]} ${d.year}',
          Offset(x + 6, 5),
          weight: FontWeight.w700,
          color: AppColors.slate700,
        );
      }
    }

    // Fila inferior: días / lunes / meses
    for (var i = 0; i < dias; i++) {
      final d = inicio.add(Duration(days: i));
      final x = i * anchoDia;
      final esHoy = d.year == hoy.year && d.month == hoy.month && d.day == hoy.day;
      switch (zoom) {
        case _Zoom.dias:
          _texto(
            canvas,
            '${d.day}',
            Offset(x + anchoDia / 2 - (d.day >= 10 ? 6 : 3), 26),
            color: esHoy ? AppColors.accent : AppColors.slate500,
            weight: esHoy ? FontWeight.w800 : FontWeight.w500,
          );
          break;
        case _Zoom.semanas:
          if (d.weekday == DateTime.monday) {
            canvas.drawLine(Offset(x, 22), Offset(x, size.height), linea);
            _texto(canvas, '${d.day}', Offset(x + 4, 26));
          }
          break;
        case _Zoom.meses:
          if (d.day == 1) {
            canvas.drawLine(Offset(x, 22), Offset(x, size.height), linea);
            _texto(canvas, _mesesCortos[d.month - 1], Offset(x + 4, 26), maxWidth: anchoDia * 28);
          }
          break;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CabeceraPainter old) =>
      old.inicio != inicio || old.dias != dias || old.anchoDia != anchoDia || old.zoom != zoom;
}

class _GrillaPainter extends CustomPainter {
  _GrillaPainter({
    required this.inicio,
    required this.dias,
    required this.anchoDia,
    required this.zoom,
    required this.filas,
    required this.altoFila,
    required this.filasProyecto,
  });

  final DateTime inicio;
  final int dias;
  final double anchoDia;
  final _Zoom zoom;
  final int filas;
  final double altoFila;
  final List<int> filasProyecto;

  @override
  void paint(Canvas canvas, Size size) {
    final fondoProyecto = Paint()..color = AppColors.slate100.withValues(alpha: 0.6);
    for (final i in filasProyecto) {
      canvas.drawRect(Rect.fromLTWH(0, i * altoFila, size.width, altoFila), fondoProyecto);
    }

    final finde = Paint()..color = AppColors.slate100.withValues(alpha: 0.7);
    final linea = Paint()
      ..color = AppColors.slate200.withValues(alpha: 0.8)
      ..strokeWidth = 1;
    for (var i = 0; i < dias; i++) {
      final d = inicio.add(Duration(days: i));
      final x = i * anchoDia;
      if (zoom == _Zoom.dias) {
        if (d.weekday >= DateTime.saturday) {
          canvas.drawRect(Rect.fromLTWH(x, 0, anchoDia, size.height), finde);
        }
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), linea);
      } else if (zoom == _Zoom.semanas && d.weekday == DateTime.monday) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), linea);
      } else if (zoom == _Zoom.meses && d.day == 1) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), linea);
      }
    }

    final sep = Paint()
      ..color = AppColors.slate100
      ..strokeWidth = 1;
    for (var r = 1; r <= filas; r++) {
      final y = r * altoFila - 0.5;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), sep);
    }
  }

  @override
  bool shouldRepaint(covariant _GrillaPainter old) =>
      old.inicio != inicio ||
      old.dias != dias ||
      old.anchoDia != anchoDia ||
      old.zoom != zoom ||
      old.filas != filas ||
      old.filasProyecto.length != filasProyecto.length;
}

class _RayadoPainter extends CustomPainter {
  _RayadoPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = color.withValues(alpha: 0.12));
    final p = Paint()
      ..color = color.withValues(alpha: 0.7)
      ..strokeWidth = 1.6;
    for (double x = -size.height; x < size.width; x += 6) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RayadoPainter old) => old.color != color;
}

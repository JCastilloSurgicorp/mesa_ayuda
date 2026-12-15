import '../models/models.dart';

/// Lógica de la vista Seguimiento (Gantt): cómo va cada tarea contra su plan
/// y la salud de cada proyecto. Sin dependencias de Flutter para poder testear.

DateTime soloFecha(DateTime d) {
  final l = d.isUtc ? d.toLocal() : d;
  return DateTime(l.year, l.month, l.day);
}

int diasEntre(DateTime a, DateTime b) =>
    soloFecha(b).difference(soloFecha(a)).inDays;

/// Situación de una tarea frente a su fecha fin planificada.
enum EstadoPlazo {
  atrasada,
  porVencer,
  noInicia,
  aTiempo,
  completaATiempo,
  completaTarde,
  sinPlan,
}

const int kDiasPorVencer = 7;

String labelPlazo(EstadoPlazo p) {
  switch (p) {
    case EstadoPlazo.atrasada:
      return 'Atrasada';
    case EstadoPlazo.porVencer:
      return 'Por vencer';
    case EstadoPlazo.noInicia:
      return 'No inicia';
    case EstadoPlazo.aTiempo:
      return 'A tiempo';
    case EstadoPlazo.completaATiempo:
      return 'Completada a tiempo';
    case EstadoPlazo.completaTarde:
      return 'Completada con atraso';
    case EstadoPlazo.sinPlan:
      return 'Sin plan';
  }
}

class TareaSeguimiento {
  TareaSeguimiento({
    required this.tarea,
    required this.proyecto,
    required this.historial,
    required this.inicioReal,
    required this.finReal,
    required this.plazo,
    required this.diasAtraso,
    required this.diasRestantes,
  });

  final Tarea tarea;
  final Proyecto? proyecto;
  final List<HistorialEstado> historial;

  /// Primer paso a `en_progreso` (o a `hecho` si nunca pasó por progreso).
  final DateTime? inicioReal;

  /// Último paso a `hecho`, solo si la tarea está hecha.
  final DateTime? finReal;
  final EstadoPlazo plazo;

  /// Días pasados de la fecha fin (atrasada o completada tarde).
  final int diasAtraso;

  /// Días que faltan para la fecha fin (solo tareas abiertas con plan).
  final int diasRestantes;

  bool get abierta => tarea.estado != 'hecho';
  bool get enEspera => abierta && tarea.bloqueada;
  bool get conAlerta =>
      plazo == EstadoPlazo.atrasada ||
      plazo == EstadoPlazo.porVencer ||
      plazo == EstadoPlazo.noInicia ||
      enEspera;

  /// Rango planificado para dibujar la barra (fin inclusive).
  DateTime? get planInicio => tarea.fechaInicio ?? tarea.fechaFin;
  DateTime? get planFin => tarea.fechaFin ?? tarea.fechaInicio;
}

TareaSeguimiento evaluarTarea(
  Tarea t,
  Proyecto? p,
  List<HistorialEstado> hist,
  DateTime hoy,
) {
  final h = soloFecha(hoy);
  final ordenado = [...hist]..sort((a, b) => a.fecha.compareTo(b.fecha));

  DateTime? primerProgreso;
  DateTime? primerHecho;
  DateTime? ultimoHecho;
  for (final e in ordenado) {
    if (e.estadoNuevo == 'en_progreso') primerProgreso ??= e.fecha;
    if (e.estadoNuevo == 'hecho') {
      primerHecho ??= e.fecha;
      ultimoHecho = e.fecha;
    }
  }
  final hecha = t.estado == 'hecho';
  final finReal = hecha ? (ultimoHecho ?? t.fechaActualizacion) : null;
  final inicioReal = primerProgreso ?? primerHecho;

  final fin = t.fechaFin;
  EstadoPlazo plazo;
  var atraso = 0;
  var restantes = 0;

  if (fin == null) {
    plazo = EstadoPlazo.sinPlan;
  } else if (hecha) {
    final real = finReal == null ? fin : soloFecha(finReal);
    atraso = diasEntre(fin, real);
    plazo = atraso > 0 ? EstadoPlazo.completaTarde : EstadoPlazo.completaATiempo;
    if (atraso < 0) atraso = 0;
  } else {
    restantes = diasEntre(h, fin);
    if (restantes < 0) {
      plazo = EstadoPlazo.atrasada;
      atraso = -restantes;
      restantes = 0;
    } else if (restantes <= kDiasPorVencer) {
      plazo = EstadoPlazo.porVencer;
    } else if (t.estado == 'pendiente' &&
        t.fechaInicio != null &&
        soloFecha(t.fechaInicio!).isBefore(h)) {
      plazo = EstadoPlazo.noInicia;
    } else {
      plazo = EstadoPlazo.aTiempo;
    }
  }

  return TareaSeguimiento(
    tarea: t,
    proyecto: p,
    historial: ordenado,
    inicioReal: inicioReal == null ? null : soloFecha(inicioReal),
    finReal: finReal == null ? null : soloFecha(finReal),
    plazo: plazo,
    diasAtraso: atraso,
    diasRestantes: restantes,
  );
}

enum SaludProyecto { atrasado, enRiesgo, aTiempo, sinPlan, cerrado }

String labelSalud(SaludProyecto s) {
  switch (s) {
    case SaludProyecto.atrasado:
      return 'Atrasado';
    case SaludProyecto.enRiesgo:
      return 'En riesgo';
    case SaludProyecto.aTiempo:
      return 'A tiempo';
    case SaludProyecto.sinPlan:
      return 'Sin plan';
    case SaludProyecto.cerrado:
      return 'Cerrado';
  }
}

class ProyectoSeguimiento {
  ProyectoSeguimiento({
    required this.proyecto,
    required this.tareas,
    required this.salud,
    required this.inicio,
    required this.fin,
    required this.avance,
  });

  final Proyecto proyecto;
  final List<TareaSeguimiento> tareas;
  final SaludProyecto salud;

  /// Rango que cubre el proyecto y sus tareas (null si no hay ninguna fecha).
  final DateTime? inicio;
  final DateTime? fin;

  /// Promedio simple del avance de sus tareas (0-100).
  final int avance;

  bool get cerrado => salud == SaludProyecto.cerrado;
  bool get objetivoVencido => proyecto.atrasado;
}

ProyectoSeguimiento evaluarProyecto(
  Proyecto p,
  List<TareaSeguimiento> ts,
  DateTime hoy,
) {
  DateTime? ini = p.fechaInicio;
  DateTime? fin = p.fechaObjetivo;
  for (final t in ts) {
    for (final d in [t.planInicio, t.inicioReal]) {
      if (d != null && (ini == null || d.isBefore(ini))) ini = d;
    }
    for (final d in [t.planFin, t.finReal]) {
      if (d != null && (fin == null || d.isAfter(fin))) fin = d;
    }
  }

  final avance = ts.isEmpty
      ? (p.estado == 'completado' ? 100 : 0)
      : (ts.map((t) => t.tarea.avanceEfectivo).reduce((a, b) => a + b) /
              ts.length)
          .round();

  SaludProyecto salud;
  if (p.estado == 'completado' || p.estado == 'cancelado') {
    salud = SaludProyecto.cerrado;
  } else if (p.atrasado || ts.any((t) => t.plazo == EstadoPlazo.atrasada)) {
    salud = SaludProyecto.atrasado;
  } else if (ts.any((t) =>
      t.plazo == EstadoPlazo.porVencer ||
      t.plazo == EstadoPlazo.noInicia ||
      t.enEspera)) {
    salud = SaludProyecto.enRiesgo;
  } else if (p.fechaObjetivo == null &&
      ts.every((t) => t.plazo == EstadoPlazo.sinPlan)) {
    salud = SaludProyecto.sinPlan;
  } else {
    salud = SaludProyecto.aTiempo;
  }

  return ProyectoSeguimiento(
    proyecto: p,
    tareas: ts,
    salud: salud,
    inicio: ini == null ? null : soloFecha(ini),
    fin: fin == null ? null : soloFecha(fin),
    avance: avance,
  );
}

/// Arma todo el seguimiento a partir de lo que devuelve la API.
List<ProyectoSeguimiento> armarSeguimiento({
  required List<Proyecto> proyectos,
  required List<Tarea> tareas,
  required List<HistorialEstado> historialTareas,
  required DateTime hoy,
}) {
  final histPorTarea = <int, List<HistorialEstado>>{};
  for (final h in historialTareas) {
    if (h.tipo != 'tarea') continue;
    histPorTarea.putIfAbsent(h.refId, () => []).add(h);
  }
  final tareasPorProyecto = <int, List<Tarea>>{};
  for (final t in tareas) {
    tareasPorProyecto.putIfAbsent(t.proyectoId, () => []).add(t);
  }
  final out = <ProyectoSeguimiento>[];
  for (final p in proyectos) {
    final ts = [
      for (final t in tareasPorProyecto[p.id] ?? const <Tarea>[])
        evaluarTarea(t, p, histPorTarea[t.id] ?? const [], hoy),
    ]..sort(_ordenTareas);
    out.add(evaluarProyecto(p, ts, hoy));
  }
  out.sort((a, b) {
    final s = a.salud.index.compareTo(b.salud.index);
    if (s != 0) return s;
    return a.proyecto.titulo.toLowerCase().compareTo(b.proyecto.titulo.toLowerCase());
  });
  return out;
}

int _ordenTareas(TareaSeguimiento a, TareaSeguimiento b) {
  final ai = a.planInicio;
  final bi = b.planInicio;
  if (ai == null && bi == null) return a.tarea.id.compareTo(b.tarea.id);
  if (ai == null) return 1;
  if (bi == null) return -1;
  final c = ai.compareTo(bi);
  return c != 0 ? c : a.tarea.id.compareTo(b.tarea.id);
}

/// Fila de la tabla "Carga por responsable".
class CargaResponsable {
  CargaResponsable(this.nombre);

  final String nombre;
  int abiertas = 0;
  int atrasadas = 0;
  int enEspera = 0;
  int hechasATiempo = 0;
  int hechasTarde = 0;

  /// null si todavía no cerró tareas con plan.
  int? get pctATiempo {
    final total = hechasATiempo + hechasTarde;
    if (total == 0) return null;
    return (hechasATiempo * 100 / total).round();
  }
}

List<CargaResponsable> cargaPorResponsable(Iterable<TareaSeguimiento> ts) {
  final map = <String, CargaResponsable>{};
  for (final t in ts) {
    final nombre = (t.tarea.asignadoANombre?.trim().isNotEmpty ?? false)
        ? t.tarea.asignadoANombre!.trim()
        : 'Sin asignar';
    final c = map.putIfAbsent(nombre, () => CargaResponsable(nombre));
    if (t.abierta) c.abiertas++;
    if (t.plazo == EstadoPlazo.atrasada) c.atrasadas++;
    if (t.enEspera) c.enEspera++;
    if (t.plazo == EstadoPlazo.completaATiempo) c.hechasATiempo++;
    if (t.plazo == EstadoPlazo.completaTarde) c.hechasTarde++;
  }
  final list = map.values.toList()
    ..sort((a, b) {
      final c = b.atrasadas.compareTo(a.atrasadas);
      return c != 0 ? c : b.abiertas.compareTo(a.abiertas);
    });
  return list;
}

import 'package:flutter_test/flutter_test.dart';
import 'package:gestor_proyectos/models/models.dart';
import 'package:gestor_proyectos/utils/seguimiento.dart';

void main() {
  final hoy = DateTime(2026, 11, 18);
  const proyecto = Proyecto(id: 1, titulo: 'P', estado: 'en_proceso');

  Tarea tarea({
    String estado = 'en_progreso',
    DateTime? inicio,
    DateTime? fin,
    List<TareaEspera> esperando = const [],
  }) =>
      Tarea(
        id: 10,
        titulo: 'T',
        estado: estado,
        proyectoId: 1,
        fechaInicio: inicio,
        fechaFin: fin,
        esperando: esperando,
      );

  HistorialEstado h(String nuevo, DateTime f) => HistorialEstado(
        id: f.millisecondsSinceEpoch,
        tipo: 'tarea',
        refId: 10,
        estadoNuevo: nuevo,
        fecha: f,
      );

  test('sin fecha fin → sin plan', () {
    final t = evaluarTarea(tarea(), proyecto, const [], hoy);
    expect(t.plazo, EstadoPlazo.sinPlan);
  });

  test('abierta con fin pasado → atrasada con días de atraso', () {
    final t = evaluarTarea(tarea(fin: DateTime(2026, 11, 10)), proyecto, const [], hoy);
    expect(t.plazo, EstadoPlazo.atrasada);
    expect(t.diasAtraso, 8);
  });

  test('vence dentro de 7 días → por vencer', () {
    final t = evaluarTarea(tarea(fin: DateTime(2026, 11, 25)), proyecto, const [], hoy);
    expect(t.plazo, EstadoPlazo.porVencer);
    expect(t.diasRestantes, 7);
  });

  test('pendiente con inicio pasado y fin lejano → no inicia', () {
    final t = evaluarTarea(
      tarea(estado: 'pendiente', inicio: DateTime(2026, 11, 1), fin: DateTime(2026, 12, 20)),
      proyecto,
      const [],
      hoy,
    );
    expect(t.plazo, EstadoPlazo.noInicia);
  });

  test('hecha después del plan → completada tarde (usa historial)', () {
    final t = evaluarTarea(
      tarea(estado: 'hecho', fin: DateTime(2026, 9, 20)),
      proyecto,
      [h('en_progreso', DateTime(2026, 9, 1)), h('hecho', DateTime(2026, 9, 22, 10))],
      hoy,
    );
    expect(t.plazo, EstadoPlazo.completaTarde);
    expect(t.diasAtraso, 2);
    expect(t.inicioReal, DateTime(2026, 9, 1));
    expect(t.finReal, DateTime(2026, 9, 22));
  });

  test('salud del proyecto: atrasado si alguna tarea está atrasada', () {
    final ts = [evaluarTarea(tarea(fin: DateTime(2026, 11, 1)), proyecto, const [], hoy)];
    expect(evaluarProyecto(proyecto, ts, hoy).salud, SaludProyecto.atrasado);
  });

  test('salud del proyecto: en riesgo si hay una tarea en espera', () {
    final ts = [
      evaluarTarea(
        tarea(
          fin: DateTime(2026, 12, 30),
          esperando: const [TareaEspera(nombre: 'Luis')],
        ),
        proyecto,
        const [],
        hoy,
      ),
    ];
    expect(evaluarProyecto(proyecto, ts, hoy).salud, SaludProyecto.enRiesgo);
  });
}

// Mobil Dart fizik prototipinden referans sonuçlar üretir (yalnızca duvarsız fizik).
//
// Mobil kaynak dosyasını göreli yolla ve yalnızca okuyarak içe aktarır; mobil
// projede hiçbir şeyi değiştirmez. Kullanım (server dizininden):
//   dart run tools/parity/dart_parity.dart [scenarios.json] [çıktı.json]
// Varsayılanlar: bu betiğin yanındaki scenarios.json ve out/dart_results.json.
import 'dart:convert';
import 'dart:io';

import '../../../mobile/lib/game/prototype/ball_simulation.dart';

const int lcgModulus = 2147483647; // 2^31 − 1 (Park–Miller)
const int lcgMultiplier = 16807;

void main(List<String> args) {
  final scenarioFile = args.isNotEmpty
      ? File(args[0])
      : File.fromUri(Platform.script.resolve('scenarios.json'));
  final outFile = args.length > 1
      ? File(args[1])
      : File.fromUri(Platform.script.resolve('out/dart_results.json'));

  final scenarios = (jsonDecode(scenarioFile.readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();
  final results = <String, Map<String, double>>{};
  for (final scenario in scenarios) {
    final sim = BallSimulation();
    for (final seg
        in (scenario['segments'] as List).cast<Map<String, dynamic>>()) {
      final steps = seg['steps'] as int;
      if (seg['invalid'] == true) {
        for (var i = 0; i < steps; i++) {
          sim.advance(sim.config.timeStep, const GameControl.invalid());
        }
      } else if (seg.containsKey('lcgSeed')) {
        var state = seg['lcgSeed'] as int;
        double next() {
          state = (state * lcgMultiplier) % lcgModulus;
          return state / lcgModulus * 4 - 2;
        }

        for (var i = 0; i < steps; i++) {
          final ix = next();
          final iy = next();
          sim.step(ix, iy);
        }
      } else {
        final x = (seg['x'] as num).toDouble();
        final y = (seg['y'] as num).toDouble();
        for (var i = 0; i < steps; i++) {
          sim.step(x, y);
        }
      }
    }
    results[scenario['name'] as String] = {
      'x': sim.x,
      'y': sim.y,
      'vx': sim.vx,
      'vy': sim.vy,
    };
  }
  final out = {
    'generator': 'tools/parity/dart_parity.dart',
    'dartVersion': Platform.version,
    'results': results,
  };
  outFile.parent.createSync(recursive: true);
  outFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(out));
  stdout.writeln('ok: ${results.length} senaryo -> ${outFile.path}');
}

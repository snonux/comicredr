import 'dart:math';

import 'package:comic_analysis/comic_analysis.dart';
import 'package:test/test.dart';

/// The share of the page's points inside a frame, asked point by point: what
/// the gate's quick count by rows must give.
double _pointByPoint(List<Panel> frames, int grid) {
  var hits = 0;
  for (var gy = 0; gy < grid; gy++) {
    for (var gx = 0; gx < grid; gx++) {
      final x = (gx + 0.5) / grid, y = (gy + 0.5) / grid;
      if (frames.any((p) => x >= p.x && x < p.right && y >= p.y && y < p.bottom)) hits++;
    }
  }
  return hits / (grid * grid);
}

void main() {
  test('the covered share of a page is the same as counted point by point', () {
    final random = Random(3);
    // Half of the edges on the grid's own points, where rounding would show.
    double edge() => random.nextBool() ? random.nextDouble() : (random.nextInt(201) + 0.5) / 200;
    for (var n = 0; n < 500; n++) {
      final frames = [
        for (var i = random.nextInt(9); i > 0; i--) Panel(edge() - 0.1, edge() - 0.1, edge() * 0.7, edge() * 0.7),
      ];
      final gate = confidenceGate(frames);
      expect(gate.coverage, closeTo(_pointByPoint(frames, 200), 1e-12), reason: '$n');
    }
  });
}

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/material.dart';

import '../models/network.dart';

/// Geometry and painting for the mesh diagram.
///
/// ## Two decisions worth not re-litigating
///
/// **The layout is deterministic and tiered, never force-directed.** A relaxed
/// graph re-settles slightly on every rebuild, so the node someone is pointing
/// at during a demo drifts under their finger. Here, position is a pure
/// function of (topology, viewport): same inputs, same pixels, every time.
/// [NetworkLayout.compute] takes no BuildContext for exactly that reason — it
/// is unit-testable.
///
/// **The painter draws edges and packets only; nodes are real widgets.** They
/// are `Positioned` on top of the `CustomPaint` in a `Stack`, so taps, ripple,
/// semantics and theming all work with no custom `hitTest` and no hand-rolled
/// text layout. Painting the node boxes too would cost all of that to save one
/// widget per node.
///
/// The wiring is a left-hand trunk rather than diagonals from the gateway: with
/// two rows of nodes, a straight drop from the gateway's centre would run
/// through the middle card of the first row. The trunk sits left of every card,
/// so no edge ever crosses a node.
class NetworkLayout {
  const NetworkLayout._({
    required this.canvasSize,
    required this.edgeRect,
    required this.gatewayRect,
    required this.nodeRects,
    required this.spine,
    required this.legs,
    required this.pathToNode,
  });

  final Size canvasSize;
  final Rect edgeRect;
  final Rect gatewayRect;

  /// Keyed by backend id.
  final Map<int, Rect> nodeRects;

  /// Shared backbone, drawn in a neutral colour: it belongs to no single node.
  final List<List<Offset>> spine;

  /// The last hop into each node, drawn in that node's health colour.
  final Map<int, List<Offset>> legs;

  /// Full polyline from the phone to each node, for the packet animation.
  final Map<int, List<Offset>> pathToNode;

  static const double _pad = 16;
  static const double _edgeW = 244;
  static const double _edgeH = 58;
  static const double _gatewayW = 252;
  static const double _gatewayH = 62;
  static const double _nodeW = 100;
  static const double _nodeH = 116;
  static const double _gap = 12;
  static const double _tierGap = 56;
  static const double _rowGap = 46;

  static NetworkLayout compute(NetworkTopology topology, Size viewport) {
    final width = math.max(viewport.width, 300.0);
    final centreX = width / 2;
    const trunkX = _pad + 2;

    final edgeRect = Rect.fromLTWH(
      centreX - _edgeW / 2,
      _pad,
      _edgeW,
      _edgeH,
    );
    final gatewayRect = Rect.fromLTWH(
      centreX - _gatewayW / 2,
      edgeRect.bottom + _tierGap,
      _gatewayW,
      _gatewayH,
    );

    // Fit to width and wrap downward. A horizontally scrolling graph hides
    // half the network off-screen, which is the one thing this screen exists
    // to avoid.
    final usable = width - _pad * 2;
    final perRow =
        ((usable + _gap) / (_nodeW + _gap)).floor().clamp(2, 3).toInt();

    final nodes = topology.nodes;
    final rows = <List<NetworkNode>>[];
    for (var i = 0; i < nodes.length; i += perRow) {
      rows.add(nodes.sublist(i, math.min(i + perRow, nodes.length)));
    }

    final nodeRects = <int, Rect>{};
    final busY = <double>[];
    var y = gatewayRect.bottom + _tierGap;

    for (final row in rows) {
      busY.add(y - _rowGap / 2);
      final rowWidth = row.length * _nodeW + (row.length - 1) * _gap;
      var x = centreX - rowWidth / 2;
      for (final node in row) {
        nodeRects[node.id] = Rect.fromLTWH(x, y, _nodeW, _nodeH);
        x += _nodeW + _gap;
      }
      y += _nodeH + _rowGap;
    }

    y -= _rowGap;

    // --- wiring -------------------------------------------------------------

    final junctionY = gatewayRect.bottom + 18;
    final lowestBus = busY.isEmpty ? junctionY : busY.last;

    final spine = <List<Offset>>[
      [
        Offset(edgeRect.center.dx, edgeRect.bottom),
        Offset(gatewayRect.center.dx, gatewayRect.top),
      ],
      [
        Offset(gatewayRect.center.dx, gatewayRect.bottom),
        Offset(gatewayRect.center.dx, junctionY),
        Offset(trunkX, junctionY),
        Offset(trunkX, lowestBus),
      ],
    ];

    for (var r = 0; r < rows.length; r++) {
      final rects = rows[r].map((n) => nodeRects[n.id]).whereType<Rect>();
      if (rects.isEmpty) continue;
      final rightmost =
          rects.map((rect) => rect.center.dx).reduce((a, b) => a > b ? a : b);
      spine.add([Offset(trunkX, busY[r]), Offset(rightmost, busY[r])]);
    }

    final legs = <int, List<Offset>>{};
    final pathToNode = <int, List<Offset>>{};
    for (var r = 0; r < rows.length; r++) {
      for (final node in rows[r]) {
        final rect = nodeRects[node.id];
        if (rect == null) continue;
        legs[node.id] = [
          Offset(rect.center.dx, busY[r]),
          Offset(rect.center.dx, rect.top),
        ];
        pathToNode[node.id] = [
          Offset(edgeRect.center.dx, edgeRect.bottom),
          Offset(gatewayRect.center.dx, gatewayRect.top),
          Offset(gatewayRect.center.dx, gatewayRect.bottom),
          Offset(gatewayRect.center.dx, junctionY),
          Offset(trunkX, junctionY),
          Offset(trunkX, busY[r]),
          Offset(rect.center.dx, busY[r]),
          Offset(rect.center.dx, rect.top),
        ];
      }
    }

    return NetworkLayout._(
      canvasSize: Size(width, y + _pad),
      edgeRect: edgeRect,
      gatewayRect: gatewayRect,
      nodeRects: nodeRects,
      spine: spine,
      legs: legs,
      pathToNode: pathToNode,
    );
  }

  /// The packet route from the phone to [nodeId].
  List<Offset> flightPath(int nodeId) => pathToNode[nodeId] ?? const <Offset>[];
}

/// Draws the wiring and the packets. Nodes are widgets, not paint.
///
/// Colours arrive fully resolved: a [CustomPainter] has no BuildContext, and
/// passing them in also keeps [shouldRepaint] a cheap field comparison.
class NetworkPainter extends CustomPainter {
  const NetworkPainter({
    required this.layout,
    required this.legColors,
    required this.dashedLegs,
    required this.spineColor,
    required this.packetColor,
    required this.packetPaths,
    required this.packetT,
    required this.revision,
  });

  final NetworkLayout layout;

  /// Node id → colour of its last hop.
  final Map<int, Color> legColors;

  /// Nodes whose link is drawn dashed: off, or never reported.
  final Set<int> dashedLegs;

  final Color spineColor;
  final Color packetColor;

  /// Empty when idle.
  final List<List<Offset>> packetPaths;
  final double packetT;

  /// Bumped when the topology is replaced, so a redraw is not missed when the
  /// geometry changes but the animation value happens to match.
  final int revision;

  @override
  void paint(Canvas canvas, Size size) {
    final spinePaint = Paint()
      ..color = spineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (final polyline in layout.spine) {
      canvas.drawPath(_polylinePath(polyline), spinePaint);
    }

    for (final entry in layout.legs.entries) {
      final paint = Paint()
        ..color = legColors[entry.key] ?? spineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final path = _polylinePath(entry.value);
      if (dashedLegs.contains(entry.key)) {
        canvas.drawPath(_dash(path), paint);
      } else {
        canvas.drawPath(path, paint);
      }
    }

    if (packetPaths.isEmpty) return;
    for (var i = 0; i < packetPaths.length; i++) {
      // A small per-packet offset so a fan-out reads as several packets in
      // flight rather than one thick one.
      final t = (packetT + i * 0.06) % 1.0;
      _paintPacket(canvas, packetPaths[i], t);
    }
  }

  void _paintPacket(Canvas canvas, List<Offset> polyline, double t) {
    final head = _pointAt(polyline, t);
    if (head == null) return;

    final glow = Paint()
      ..color = packetColor.withOpacity(0.55)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    canvas.drawCircle(head, 6, glow);

    // A short comet tail: three samples behind the head, fading out.
    for (var i = 1; i <= 3; i++) {
      final tail = _pointAt(polyline, t - i * 0.022);
      if (tail == null) continue;
      canvas.drawCircle(
        tail,
        4.0 - i * 0.7,
        Paint()..color = packetColor.withOpacity(0.32 - i * 0.08),
      );
    }

    canvas.drawCircle(head, 4.5, Paint()..color = packetColor);
  }

  static Path _polylinePath(List<Offset> points) {
    final path = Path();
    if (points.isEmpty) return path;
    path.moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    return path;
  }

  /// Hand-rolled dashing — Flutter has no dashed stroke and this is not worth
  /// a dependency.
  static Path _dash(Path source, {double on = 6, double off = 5}) {
    final result = Path();
    for (final metric in source.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = math.min(distance + on, metric.length);
        result.addPath(metric.extractPath(distance, next), Offset.zero);
        distance = next + off;
      }
    }
    return result;
  }

  /// Position at [t] along a polyline, measured by arc length so the packet
  /// travels at a constant speed regardless of segment lengths.
  static Offset? _pointAt(List<Offset> points, double t) {
    if (points.length < 2) return null;
    if (t <= 0) return points.first;
    if (t >= 1) return points.last;

    var total = 0.0;
    final lengths = <double>[];
    for (var i = 0; i < points.length - 1; i++) {
      final len = (points[i + 1] - points[i]).distance;
      lengths.add(len);
      total += len;
    }
    if (total <= 0) return points.first;

    var target = total * t;
    for (var i = 0; i < lengths.length; i++) {
      if (target <= lengths[i]) {
        final f = lengths[i] == 0 ? 0.0 : target / lengths[i];
        return Offset.lerp(points[i], points[i + 1], f);
      }
      target -= lengths[i];
    }
    return points.last;
  }

  @override
  bool shouldRepaint(NetworkPainter old) =>
      old.revision != revision ||
      old.packetT != packetT ||
      old.packetPaths.length != packetPaths.length ||
      old.spineColor != spineColor ||
      old.packetColor != packetColor ||
      !mapEquals(old.legColors, legColors) ||
      !setEquals(old.dashedLegs, dashedLegs);
}

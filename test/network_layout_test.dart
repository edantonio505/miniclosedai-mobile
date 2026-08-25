import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/models/network.dart';
import 'package:miniclosedai_mobile/widgets/network_graph.dart';

/// Layout is a pure function of (topology, viewport) precisely so it can be
/// tested here — no BuildContext, no binding, no golden files.
void main() {
  NetworkNode node(int id, String url) => NetworkNode(
        backend: Backend(
          id: id,
          name: 'node$id',
          kind: BackendKind.ollama,
          baseUrl: url,
          enabled: true,
          isBuiltin: false,
        ),
        health: NodeHealth.online,
      );

  NetworkTopology topologyOf(List<NetworkNode> nodes) => NetworkTopology(
        edge: const EdgeInfo(gatewayUrl: 'https://example:8095'),
        nodes: nodes,
        fetchedAt: DateTime(2026, 8, 23),
      );

  /// The live mesh: six backends across four localities.
  NetworkTopology sixNodes() => topologyOf([
        node(1, 'http://localhost:11434'),
        node(25, 'http://192.168.0.110:8008/v1'),
        node(28, 'https://192.168.0.110:8090'),
        node(32, 'https://173.77.68.68:8090'),
        node(20, 'https://app.interdataresearch.ai'),
        node(30, 'https://app.interdataresearch.ai'),
      ]);

  const phone = Size(392, 0);

  group('determinism', () {
    test('same topology and viewport produce identical geometry', () {
      // If this ever fails, a node moves under the finger of whoever is being
      // shown the app.
      final a = NetworkLayout.compute(sixNodes(), phone);
      final b = NetworkLayout.compute(sixNodes(), phone);
      expect(a.canvasSize, b.canvasSize);
      expect(a.edgeRect, b.edgeRect);
      expect(a.gatewayRect, b.gatewayRect);
      for (final id in a.nodeRects.keys) {
        expect(a.nodeRects[id], b.nodeRects[id], reason: 'node $id moved');
      }
    });
  });

  group('wrapping', () {
    test('six nodes fill two rows of three on a phone', () {
      final layout = NetworkLayout.compute(sixNodes(), phone);
      expect(layout.nodeRects.length, 6);
      final rows = <double, int>{};
      for (final rect in layout.nodeRects.values) {
        rows[rect.top] = (rows[rect.top] ?? 0) + 1;
      }
      expect(rows.length, 2);
      expect(rows.values.every((count) => count == 3), isTrue);
    });

    test('never exceeds the viewport width', () {
      // Growing downward is fine; growing sideways would push half the mesh
      // off-screen, which is the one thing this screen exists to prevent.
      final layout = NetworkLayout.compute(sixNodes(), phone);
      expect(layout.canvasSize.width, phone.width);
      for (final rect in layout.nodeRects.values) {
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(phone.width));
      }
    });

    test('no two node cards overlap', () {
      final layout = NetworkLayout.compute(sixNodes(), phone);
      final rects = layout.nodeRects.values.toList();
      for (var i = 0; i < rects.length; i++) {
        for (var j = i + 1; j < rects.length; j++) {
          expect(rects[i].overlaps(rects[j]), isFalse,
              reason: 'cards $i and $j overlap');
        }
      }
    });

    test('a single node still lays out', () {
      final layout =
          NetworkLayout.compute(topologyOf([node(1, 'http://localhost')]), phone);
      expect(layout.nodeRects.length, 1);
      expect(layout.canvasSize.height, greaterThan(0));
    });

    test('an empty mesh does not throw', () {
      final layout = NetworkLayout.compute(topologyOf(const []), phone);
      expect(layout.nodeRects, isEmpty);
      expect(layout.canvasSize.height, greaterThan(0));
    });
  });

  group('tiers', () {
    test('the edge sits above the gateway, which sits above the nodes', () {
      final layout = NetworkLayout.compute(sixNodes(), phone);
      expect(layout.edgeRect.bottom, lessThan(layout.gatewayRect.top));
      for (final rect in layout.nodeRects.values) {
        expect(layout.gatewayRect.bottom, lessThan(rect.top));
      }
    });
  });

  group('flight paths', () {
    test('every node has a route from the phone', () {
      final layout = NetworkLayout.compute(sixNodes(), phone);
      for (final id in layout.nodeRects.keys) {
        final path = layout.flightPath(id);
        expect(path.length, greaterThan(1), reason: 'node $id has no route');
        // Starts at the phone, ends at the node.
        expect(path.first.dy, layout.edgeRect.bottom);
        expect(path.last.dy, layout.nodeRects[id]!.top);
      }
    });

    test('an unknown node id yields no route rather than throwing', () {
      final layout = NetworkLayout.compute(sixNodes(), phone);
      expect(layout.flightPath(9999), isEmpty);
    });
  });
}

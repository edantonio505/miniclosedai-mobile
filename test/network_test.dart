import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/models/network.dart';

/// Fixtures below are transcribed verbatim from live responses of a real
/// MiniClosedAI instance, so the shapes cannot drift into wishful thinking.
/// In particular the `enabled` inconsistency between the two endpoints is
/// real, observed, and the reason the coercion helpers exist.
void main() {
  group('boolean coercion', () {
    test('accepts the SQLite integer from /api/backends', () {
      // GET /api/backends returns the raw column: enabled: 1
      expect(asBool(1), isTrue);
      expect(asBool(0), isFalse);
    });

    test('accepts the JSON bool from /api/models', () {
      // The same field inside GET /api/models comes back as a real bool.
      expect(asBool(true), isTrue);
      expect(asBool(false), isFalse);
    });

    test('falls back rather than guessing when the key is missing', () {
      expect(asBool(null, orElse: true), isTrue);
      expect(asBool(null, orElse: false), isFalse);
      expect(asBool('nonsense', orElse: true), isTrue);
    });

    test('asBoolOrNull keeps "not reported" distinct from false', () {
      // Load-bearing: a node whose health was never reported must render as
      // unknown, never as down.
      expect(asBoolOrNull(null), isNull);
      expect(asBoolOrNull(false), isFalse);
      expect(asBoolOrNull(0), isFalse);
      expect(asBoolOrNull('unexpected'), isNull);
    });
  });

  group('Backend.fromJson', () {
    test('parses a /api/backends row', () {
      final b = Backend.fromJson(const {
        'id': 30,
        'name': 'interdata (voice)',
        'kind': 'voice',
        'base_url': 'https://app.interdataresearch.ai',
        'headers': {},
        'enabled': 1,
        'is_builtin': 0,
        'created_at': '2026-07-10 04:48:12',
        'auto_source_backend_id': 20,
        'api_key_set': true,
      });
      expect(b.id, 30);
      expect(b.kind, BackendKind.voice);
      expect(b.enabled, isTrue);
      expect(b.isBuiltin, isFalse);
      expect(b.autoSourceBackendId, 20);
      expect(b.apiKeySet, isTrue);
      expect(b.locality, Locality.hosted);
      expect(b.createdAt, isNotNull);
    });

    test('parses a /api/models entry, ignoring its extra keys', () {
      // Same factory, different endpoint: this shape adds `running` and
      // `models` and drops auto_source_backend_id / api_key_set.
      final b = Backend.fromJson(const {
        'id': 25,
        'name': 'Bonsai Ternary',
        'kind': 'openai',
        'base_url': 'http://192.168.0.110:8008/v1',
        'enabled': true,
        'is_builtin': false,
        'running': false,
        'models': <dynamic>[],
      });
      expect(b.id, 25);
      expect(b.kind, BackendKind.openai);
      expect(b.enabled, isTrue);
      expect(b.autoSourceBackendId, isNull);
      expect(b.locality, Locality.lan);
    });

    test('names an unnamed backend rather than rendering blank', () {
      final b = Backend.fromJson(const {'id': 7, 'name': '   '});
      expect(b.name, 'Backend 7');
      expect(b.kind, BackendKind.unknown);
      // Absent `enabled` means the column was not selected, not "switched off".
      expect(b.enabled, isTrue);
    });
  });

  group('classifyLocality', () {
    test('recognises the gateway host', () {
      expect(classifyLocality('http://localhost:11434'), Locality.loopback);
      expect(classifyLocality('http://127.0.0.1:8000'), Locality.loopback);
      expect(classifyLocality('http://0.0.0.0:8095'), Locality.loopback);
    });

    test('strips port and path before judging', () {
      // The live Bonsai node is stored with a /v1 suffix.
      expect(classifyLocality('http://192.168.0.110:8008/v1'), Locality.lan);
    });

    test('handles the 172.16/12 boundary by octet, not by prefix string', () {
      // '172.16'.startsWith would also swallow 172.160.x — which is public.
      expect(classifyLocality('http://172.15.0.1'), Locality.publicIp);
      expect(classifyLocality('http://172.16.0.1'), Locality.lan);
      expect(classifyLocality('http://172.31.255.254'), Locality.lan);
      expect(classifyLocality('http://172.32.0.1'), Locality.publicIp);
      expect(classifyLocality('http://172.160.0.1'), Locality.publicIp);
    });

    test('separates a public literal from a hostname', () {
      expect(classifyLocality('https://173.77.68.68:8090'), Locality.publicIp);
      expect(
          classifyLocality('https://app.interdataresearch.ai'), Locality.hosted);
      expect(classifyLocality('https://models.example.com:443'), Locality.hosted);
    });

    test('tolerates junk and a missing scheme', () {
      expect(classifyLocality(null), Locality.unknown);
      expect(classifyLocality(''), Locality.unknown);
      // The column is free text, so a bare host:port has to work.
      expect(classifyLocality('192.168.1.5:9000'), Locality.lan);
    });
  });

  group('NodeHealth.from', () {
    test('disabled beats everything else', () {
      expect(NodeHealth.from(enabled: false, running: true),
          NodeHealth.disabled);
      expect(NodeHealth.from(enabled: false, running: null),
          NodeHealth.disabled);
    });

    test('enabled but unreachable is degraded, not disabled', () {
      // This is backend 25 on the live server, and the distinction is the
      // whole point of the health row.
      expect(NodeHealth.from(enabled: true, running: false),
          NodeHealth.degraded);
    });

    test('silence is unknown, never down', () {
      expect(NodeHealth.from(enabled: true, running: null), NodeHealth.unknown);
    });

    test('reachable is online', () {
      expect(NodeHealth.from(enabled: true, running: true), NodeHealth.online);
    });
  });

  group('ModelInfo', () {
    test('reads the nested details block', () {
      final m = ModelInfo.fromJson(const {
        'name': 'qwen3.8:latest',
        'size': 17741872154,
        'details': {
          'family': 'qwen35',
          'parameter_size': '27.3B',
          'quantization_level': 'Q4_K_M',
          'context_length': 262144,
        },
        'capabilities': ['completion', 'tools', 'thinking', 'vision'],
      });
      expect(m.parameterSize, '27.3B');
      expect(m.quantization, 'Q4_K_M');
      expect(m.contextLabel, '256k ctx');
      expect(m.sizeLabel, '16.5 GB');
      expect(m.hasVision, isTrue);
      expect(m.hasTools, isTrue);
      expect(m.isProxied, isFalse);
    });

    test('survives a missing details block entirely', () {
      final m = ModelInfo.fromJson(const {'name': 'bare'});
      expect(m.name, 'bare');
      expect(m.parameterSize, isNull);
      expect(m.contextLabel, '');
      expect(m.sizeLabel, '');
      expect(m.capabilities, isEmpty);
    });

    test('hides the placeholder size of a proxied model', () {
      final m = ModelInfo.fromJson(const {
        'name': 'remote-model',
        'remote_model': 'remote-model',
        'remote_host': 'https://example.invalid:443',
        'size': 308,
        'details': {'parameter_size': '2.81T'},
      });
      // Not surfaced in the UI — the flag exists only so weights held
      // elsewhere are kept out of a node's resident total.
      expect(m.isProxied, isTrue);
      // 308 bytes is a placeholder, not weights — a "0.0 GB" chip would lie.
      expect(m.sizeLabel, '');
    });

    test('ignores non-string capability entries', () {
      final m = ModelInfo.fromJson(const {
        'name': 'x',
        'capabilities': ['tools', 7, null],
      });
      expect(m.capabilities, ['tools']);
    });
  });

  group('BackendCatalogEntry', () {
    test('parses a node with catalog and health together', () {
      final e = BackendCatalogEntry.fromJson(const {
        'id': 1,
        'name': 'Ollama (built-in)',
        'kind': 'ollama',
        'base_url': 'http://localhost:11434',
        'enabled': true,
        'running': true,
        'models': [
          {'name': 'a'},
          {'name': 'b'},
        ],
      });
      expect(e.backend.id, 1);
      expect(e.running, isTrue);
      expect(e.models.length, 2);
    });

    test('a node with no models array is empty, not broken', () {
      final e = BackendCatalogEntry.fromJson(const {'id': 25, 'running': false});
      expect(e.models, isEmpty);
      expect(e.running, isFalse);
    });
  });

  group('node ordering', () {
    NetworkNode node(int id, String url, BackendKind kind) => NetworkNode(
          backend: Backend(
            id: id,
            name: 'n$id',
            kind: kind,
            baseUrl: url,
            enabled: true,
            isBuiltin: false,
          ),
          health: NodeHealth.online,
        );

    test('groups by locality, then kind, then id', () {
      final nodes = [
        node(32, 'https://173.77.68.68:8090', BackendKind.voice),
        node(20, 'https://app.interdataresearch.ai', BackendKind.ollama),
        node(1, 'http://localhost:11434', BackendKind.ollama),
        node(25, 'http://192.168.0.110:8008/v1', BackendKind.openai),
      ]..sort(compareNodes);
      expect(nodes.map((n) => n.id).toList(), [1, 25, 32, 20]);
    });

    test('health is not part of the ordering', () {
      // A node going down mid-demo must not jump position.
      final up = node(1, 'http://localhost:11434', BackendKind.ollama);
      final down = up.copyWith(health: NodeHealth.degraded);
      final other = node(2, 'http://localhost:11434', BackendKind.ollama);
      expect(compareNodes(down, other), compareNodes(up, other));
    });
  });

  group('NetworkNode', () {
    test('excludes proxied weights from the resident total', () {
      final n = NetworkNode(
        backend: Backend(
          id: 1,
          name: 'local',
          kind: BackendKind.ollama,
          baseUrl: 'http://localhost:11434',
          enabled: true,
          isBuiltin: true,
        ),
        health: NodeHealth.online,
        models: const [
          ModelInfo(name: 'resident', sizeBytes: 4 * 1024 * 1024 * 1024),
          // Another machine's disk — counting it would overstate this node.
          ModelInfo(
              name: 'proxied',
              sizeBytes: 900 * 1024 * 1024 * 1024,
              remoteHost: 'https://example.invalid'),
        ],
      );
      expect(n.residentBytes, 4 * 1024 * 1024 * 1024);
    });
  });
}

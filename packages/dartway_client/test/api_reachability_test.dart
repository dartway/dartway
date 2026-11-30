import 'dart:async';

import 'package:dartway_client/dartway_client.dart';
import 'package:dartway_client/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

class _ProbedTransport implements DwHttpTransport, DwHealthTransport {
  _ProbedTransport(this.calls);
  final DwHttpTransport calls;
  final result = Completer<bool>();
  final probes = <Uri>[];
  @override
  Future<bool> probeHealth(Uri uri) {
    probes.add(uri);
    return result.future;
  }

  @override
  Future<DwHttpReply> post(DwHttpPost post) => calls.post(post);

  @override
  void close() {}
}

void main() {
  late _ProbedTransport transport;
  late DwAppClient client;
  setUp(() async {
    final server = DwFakeServer(protocol: roomsProtocol)
      ..onRequest<ListRooms>((_, _) => const DwCallOk([]));
    transport = _ProbedTransport(server.httpTransport);
    client = DwAppClient(
      protocol: roomsProtocol,
      baseUrl: Uri.parse('https://example.test/api'),
      appVersion: '1.0.0+1',
      httpTransport: transport,
    );
    await client.start();
  });
  tearDown(() => client.stop());
  test('concurrent failures share one application health probe', () async {
    expect(client.apiReachability, DwApiReachability.unknown);
    final probes = [
      client.checkApiReachability(),
      client.checkApiReachability(),
    ];
    expect(transport.probes.single.path, '/api/dw/health');
    transport.result.complete(false);
    await Future.wait(probes);
    expect(client.apiReachability, DwApiReachability.unreachable);
    await client.checkApiReachability();
    expect(transport.probes, hasLength(1));
  });
  test('a newer valid API reply overrides a delayed negative probe', () async {
    final pending = client.checkApiReachability();
    await client.fetch(const ListRooms());
    transport.result.complete(false);
    await pending;
    expect(client.apiReachability, DwApiReachability.reachable);
  });
}

import 'dart:convert';

import 'package:dartway_core_server/dartway_core_server.dart';
import 'package:test/test.dart';

import 'support/test_app.dart';

void main() {
  final harness = useHarness(
    build: (app, config) => app.server(
      config,
      settings: const DwServerSettings(
        alertsPerMinute: 100,
        trustedProxyNetworks: ['127.0.0.0/8', '::1/128'],
      ),
    ),
  );

  Map<String, Object?> report({String device = 'device-1'}) => {
    'deviceId': device,
    'errorType': 'StateError',
    'error': 'StateError: broken',
    'stackTrace':
        '#0 dart:core-patch/noise\n#1 package:flutter/noise\n#2 package:dartway_core_flutter/noise\n#3 package:app/feature.dart:42',
    'platform': 'android',
    'appVersion': '1.2.3+4',
    'route': '/checkout',
    'featureIds': ['checkout'],
    'entries': {'account': 'forged', 'tenant': 'north'},
    'count': 2,
  };

  var peerSequence = 0;
  Future<DwTestAnswer> send(
    Map<String, Object?> value, {
    String? token,
    String? peer,
  }) {
    final sequence = peerSequence++;
    final resolvedPeer =
        peer ?? '10.0.${sequence ~/ 250}.${sequence % 250 + 1}';
    return harness()
        .caller(token: token)
        .raw(
          'POST',
          DwHttpContract.clientErrorPath,
          headers: {
            'content-type': 'application/json',
            'x-forwarded-for': resolvedPeer,
            if (token != null)
              'authorization': '${DwHttpContract.bearerPrefix}$token',
          },
          body: utf8.encode(jsonEncode(value)),
        );
  }

  test(
    'valid anonymous reports enter alerts with server-derived context and signature',
    () async {
      final value = report()..['errorType'] = 'AnonymousReportError';
      (value['entries'] as Map<String, String>).addAll({
        'installId': 'a' * 32,
        'runId': 'b' * 32,
      });
      final answer = await send(value);
      expect(answer.status, 204);
      const signature =
          'client|android|AnonymousReportError|package:app/feature.dart:42|anon';
      await eventually(
        () => harness().app.alerts.incidents.any(
          (incident) => incident.signature == signature,
        ),
      );
      final incident = harness().app.alerts.incidents.singleWhere(
        (incident) => incident.signature == signature,
      );
      expect(incident.where, 'client android /checkout');
      expect(incident.accountId, isNull);
      expect('${incident.error}', contains('tenant: north'));
      expect('${incident.error}', isNot(contains('account: forged')));
      expect(incident.installId, 'a' * 32);
      expect(incident.runId, 'b' * 32);
      expect('${incident.error}', isNot(contains('installId:')));
      expect(incident.signature, signature);
      expect(incident.signature, isNot(startsWith('command ')));
    },
  );

  test('field caps and device rate limits are enforced', () async {
    final oversized = report()..['route'] = List.filled(513, 'x').join();
    expect((await send(oversized)).status, 400);
    for (var i = 0; i < 30; i++) {
      expect((await send(report(device: 'limited'))).status, 204);
    }
    expect((await send(report(device: 'limited'))).status, 429);
  });

  test('dart2js types and an empty or missing stack are accepted', () async {
    final web = report(device: 'web')
      ..['errorType'] = 'minified:Xy<Foo>'
      ..remove('stackTrace');
    expect((await send(web)).status, 204);
    await eventually(
      () => harness().app.alerts.incidents.any(
        (incident) =>
            incident.signature == 'client|android|minified:Xy<Foo>||anon',
      ),
    );
  });

  test('authenticated reports use the server account', () async {
    final (_, session) = await harness().signedIn('reporter@example.com');
    final answer = await send(
      report(device: 'authenticated'),
      token: session.token,
    );
    expect(answer.status, 204);
    await eventually(
      () => harness().app.alerts.incidents.any(
        (incident) => incident.accountId == session.id,
      ),
    );
  });

  test('two signed-in accounts coalesce into one outbox row', () async {
    final (_, first) = await harness().signedIn('first-report@example.com');
    final (_, second) = await harness().signedIn('second-report@example.com');
    final firstReport = report(device: 'first-account')
      ..['errorType'] = 'CoalescingStateError';
    final secondReport = report(device: 'second-account')
      ..['errorType'] = 'CoalescingStateError';
    expect((await send(firstReport, token: first.token)).status, 204);
    expect((await send(secondReport, token: second.token)).status, 204);
    await eventually(() async {
      final rows = await harness().db.query(
        'SELECT repeat_count FROM dw_alert_outbox WHERE signature = @signature',
        params: {
          'signature':
              'client|android|CoalescingStateError|package:app/feature.dart:42|auth',
        },
      );
      return rows.length == 1 && rows.single.get<int>('repeat_count') == 3;
    }, timeout: const Duration(seconds: 30));
  });

  test(
    'malformed requests consume the peer budget before body parsing',
    () async {
      for (var i = 0; i < 60; i++) {
        expect((await send({'bad': i}, peer: '10.9.0.1')).status, 400);
      }
      expect((await send({'bad': true}, peer: '10.9.0.1')).status, 429);
    },
  );

  test('a maximal client-built body is accepted', () async {
    final value = DwClientErrorReport.bounded(
      deviceId: List.filled(128, 'd').join(),
      errorType: List.filled(1000, 't').join(),
      error: List.filled(10000, 'e').join(),
      stackTrace: List.filled(30000, 's').join(),
      platform: List.filled(100, 'p').join(),
      appVersion: List.filled(200, 'v').join(),
      route: List.filled(5000, 'r').join(),
      featureIds: List.filled(100, List.filled(500, 'f').join()),
      entries: {
        for (var i = 0; i < 50; i++)
          'key-$i-${List.filled(100, 'k').join()}': List.filled(
            1000,
            'v',
          ).join(),
      },
      count: 1 << 40,
    ).toJson();
    expect(
      utf8.encode(jsonEncode(value)).length,
      lessThanOrEqualTo(DwClientErrorReport.maxBodyBytes),
    );
    expect((await send(value)).status, 204);
  });

  test('control characters do not reach incident locations', () async {
    final value = report(device: 'controlled')
      ..['platform'] = 'and\nroid'
      ..['route'] = '/check\u0000out';
    expect((await send(value)).status, 204);
    await eventually(
      () => harness().app.alerts.incidents.any(
        (incident) => incident.where == 'client and roid /check out',
      ),
    );
  });

  test('rotating device ids cannot bypass the peer limit', () async {
    var rejected = false;
    for (var i = 0; i < 100; i++) {
      final answer = await send(report(device: 'rotated-$i'), peer: '10.8.0.1');
      if (answer.status == 429) {
        rejected = true;
        break;
      }
    }
    expect(rejected, isTrue);
  });
}

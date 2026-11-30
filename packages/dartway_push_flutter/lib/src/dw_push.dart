import 'dart:async';

import 'package:dartway_core_flutter/dartway_core_flutter.dart';
import 'package:dartway_push_shared/dartway_push_shared.dart';
import 'package:flutter/foundation.dart';

import 'dw_push_notifications.dart';
import 'dw_push_transport_client.dart';

/// Push notifications for a DartWay app — `dw.plugins.push`.
///
/// ```dart
/// dw = DwFlutterCore(
///   ...,
///   protocol: DwWireProtocol(dwPushProtocolEntries, include: appProtocol),
///   plugins: [
///     DwSharedPreferences(),
///     DwPush(transports: [DwRuStorePush(), DwFirebasePush(webVapidKey: key)]),
///   ],
/// );
///
/// dw.plugins.push.opened.listen((opened) => router.go(opened.link ?? '/'));
/// await dw.plugins.push.requestPermission();   // when the user understands why
/// ```
///
/// On `dw.init()` it checks the protocol and returns; everything that asks the
/// platform — which transport this device can use, listening, the permission,
/// the token, the notification that started the app — continues in the
/// background, off the app's start. Those are vendor SDK calls that may never
/// answer (on iOS, firebase_messaging waits for an APNs registration that the
/// simulator, or a bundle id differing from `GoogleService-Info.plist`, never
/// delivers), and one of them awaited in `init` kept an app on its splash for
/// good (#294). A push that arrives a second late costs nothing; an app that
/// does not open costs everything. A call still unanswered after
/// [reportUnansweredAfter] is reported and, within the background start
/// itself, still waited for — a late answer there costs nothing either. The
/// two calls the app makes on the user's behalf, [requestPermission] and
/// [permission], cannot afford the same patience: past [permissionDeadline]
/// they answer [DwPushPermission.unanswered] — honestly unknown, never a
/// guess — rather than leave a button waiting forever (#338).
///
/// From then on it keeps the server's registration in
/// step with two facts that arrive independently: the device token and the
/// signed-in account. Whenever both are known and that pair has not been
/// registered, it sends `DwRegisterPushToken` — once per pair: a token
/// refresh, a sign-in and an account switch each cost one call, a restart
/// costs one, repeats cost none. A sign-out needs no call: the registration is
/// bound to the session key, and the server stops sending when it is revoked.
///
/// Everything it needs comes from the core it is initialized with; it never
/// reads the app's `dw`, which does not exist yet while its constructor runs
/// (#54).
const defaultRegistrationRetryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 4),
  Duration(seconds: 8),
  Duration(seconds: 16),
  Duration(seconds: 32),
  Duration(seconds: 60),
];

class DwPush extends DwFlutterPlugin {
  DwPush({
    required List<DwPushTransportClient> transports,
    this.platform,
    this.isEnabled,
    this.reportUnansweredAfter = const Duration(seconds: 10),
    this.permissionDeadline = const Duration(seconds: 10),
    this.registrationRetryDelays = defaultRegistrationRetryDelays,
  }) : transports = List.unmodifiable(transports);

  /// How long the plugin waits before each retry of a registration whose
  /// answer was lost (a timeout): bounded, growing, and ended by the API
  /// coming back, a new token, a sign-in or a pause. After the last delay the
  /// attempt is closed as failed.
  final List<Duration> registrationRetryDelays;

  /// The transports this app ships, most preferred first: the first that
  /// supports the platform and is available on the device is used.
  final List<DwPushTransportClient> transports;

  /// The platform registered with the token; by default this build's.
  final DwPushPlatform? platform;

  /// Whether the user wants notifications on this device, as the app keeps
  /// it; asked once at start. `false` starts paused — no registration until
  /// [resume]. Without it push is on.
  final Future<bool> Function()? isEnabled;

  /// How long a platform call of the background start may stay unanswered
  /// before it is reported through the error pipeline, naming the call. The
  /// report does not cancel it: the answer is still taken whenever it comes.
  final Duration reportUnansweredAfter;

  /// How long [requestPermission] and [permission] wait for the transport to
  /// attach, and how long [permission] then waits for the platform's own
  /// answer, before giving up with [DwPushPermission.unanswered] (#338).
  /// Separate from [reportUnansweredAfter] on purpose: that one only decides
  /// when a *background* call is reported, and a project lowering it to see
  /// trouble sooner must not, as a side effect, also make these two give up
  /// sooner on the user's behalf. Ten seconds by default — the same figure
  /// [reportUnansweredAfter] already used for this before the two were split
  /// apart, and this wait is a technical one (the transport attaching, or the
  /// platform answering with no dialog involved), not a human one, so there
  /// is no reason to be more generous. [requestPermission]'s own call to the
  /// platform is never bounded by this: it may be showing the user a system
  /// dialog, and their time answering it is not silence.
  final Duration permissionDeadline;

  /// A failing transport costs push, not the app.
  @override
  bool get blocksStartup => false;

  late final DwFlutterCore _core;
  DwPushTransportClient? _transport;

  /// Completes once the transport is chosen and attached — with `null` when
  /// none can run here. What asks the transport waits for it.
  final Completer<DwPushTransportClient?> _attached = Completer();
  bool _disposed = false;
  StreamSubscription<int?>? _accounts;

  String? _token;
  Future<void>? _tokenFetch;
  String? _delayedId;
  String? _delayedToken;
  int? _accountId;
  (int, String)? _registered;
  bool _registering = false;
  StreamSubscription<DwApiReachability>? _reachability;
  Timer? _registrationRetry;
  int _registrationRetries = 0;
  int _registrationGeneration = 0;

  final List<DwPushOpened> _pendingOpens = [];
  late final StreamController<DwPushOpened> _opened =
      StreamController.broadcast(onListen: _flushOpens);
  final StreamController<DwPushReceived> _received =
      StreamController.broadcast();

  /// The transport in use; `null` when none can run here, and until the
  /// background start has chosen one.
  DwPushTransportClient? get transport => _transport;

  /// The device token, once issued.
  String? get token => _token;

  /// Opened notifications. Those opened before anything listened — the one
  /// that started the app — are held and delivered to the first listener.
  Stream<DwPushOpened> get opened => _opened.stream;

  /// Notifications that arrived while the app was on screen.
  Stream<DwPushReceived> get received => _received.stream;

  @override
  Future<void> init(DwFlutterToolbox core) async {
    if (core is! DwFlutterCore) {
      throw StateError(
        'DwPush registers tokens through the data layer: declare it on a '
        'DwFlutterCore, not a plain DwFlutterToolbox.',
      );
    }
    _core = core;
    for (final type in [DwRegisterPushToken, DwUnregisterPushToken]) {
      if (!core.client.protocol.knows(type)) {
        throw StateError(
          'The app protocol does not register $type: build it as '
          'DwWireProtocol(dwPushProtocolEntries, include: appProtocol).',
        );
      }
    }

    // The account first: the client reads the stored session after the
    // plugins start, and its stream replays whatever it holds.
    _accounts = core.client.accountIdStream.listen((accountId) {
      // A sign-out revokes the key the registration was bound to: the next
      // sign-in, even as the same account, registers under its new key.
      if (accountId == null) _registered = null;
      if (accountId != _accountId) _cancelRegistrationRetry();
      _accountId = accountId;
      unawaited(_sync());
    });
    // The API came back: the registration whose answer was lost goes out now
    // instead of waiting for its next backoff slot.
    _reachability = core.client.apiReachabilityStream.listen((reachability) {
      if (reachability != DwApiReachability.reachable) return;
      final retry = _registrationRetry;
      if (retry == null || _registering) return;
      retry.cancel();
      _registrationRetry = null;
      unawaited(_sync());
    });
    unawaited(_start());
  }

  /// The part of the start that asks the platform, run after `init` returned.
  /// Its failures are reported rather than thrown: nothing awaits it.
  Future<void> _start() async {
    try {
      final enabled = await _answer(
        'isEnabled',
        () async => await isEnabled?.call() ?? true,
      );
      // The app's own pause() or resume() since init returned is the newer
      // word, and a stored choice that arrives after it does not undo it.
      if (!enabled && !_chosen) _paused = true;
      final transport = await _select();
      if (transport == null || _disposed) {
        _attached.complete(null);
        return;
      }
      await _answer(
        'attach',
        () => transport.attach(
          DwPushTransportEvents(
            onToken: _onToken,
            onOpened: _onOpened,
            onReceived: _onReceived,
          ),
        ),
      );
      if (_disposed) {
        // Disposed while attaching: nothing detaches a transport it never saw.
        await transport.detach();
        _attached.complete(null);
        return;
      }
      _transport = transport;
      _attached.complete(transport);
      // Apart, so that one call that never answers holds up only itself.
      await Future.wait([
        () async {
          if (await _answer('permission', transport.permission) ==
              DwPushPermission.granted) {
            await _fetchToken();
          }
        }(),
        () async {
          if (await _answer('takeInitialOpen', transport.takeInitialOpen)
              case final data?) {
            _onOpened(data, DwPushOpenSource.coldStart);
          }
        }(),
      ]);
    } catch (error, stackTrace) {
      if (!_attached.isCompleted) _attached.complete(null);
      _core.handleError(error, stackTrace, source: DwErrorSource.client);
    }
  }

  /// [call], reported once if it has not answered after
  /// [reportUnansweredAfter] — and still awaited: a late answer is an answer.
  Future<T> _answer<T>(String name, Future<T> Function() call) async {
    final watch = Timer(reportUnansweredAfter, () {
      if (_disposed) return;
      _core.handleError(
        TimeoutException(
          'push: $name did not answer in '
          '${reportUnansweredAfter.inMilliseconds} ms — push waits for it, '
          'the app does not',
          reportUnansweredAfter,
        ),
        StackTrace.current,
        source: DwErrorSource.client,
      );
    });
    try {
      return await call();
    } finally {
      watch.cancel();
    }
  }

  /// Asks the user for permission — at a moment they understand why — and
  /// registers the token when the answer is yes.
  ///
  /// Waits for the transport to attach only up to [permissionDeadline] — on
  /// iOS `attach` awaits an APNs registration that a wrong bundle id, or no
  /// signal, never delivers (#338), and a caller asking on the user's behalf
  /// cannot be left waiting forever the way the background start itself is.
  /// Past that point the answer is [DwPushPermission.unanswered]: the real
  /// state is unknown, not "nobody has asked" ([DwPushPermission.notDetermined])
  /// and not a guess at what the platform would have said — the silence
  /// itself is already reported by [_answer], for whichever call is still in
  /// flight. Once attached, the platform's own answer is not bounded by
  /// this: it may be showing the user a system dialog.
  Future<DwPushPermission> requestPermission() async {
    final transport = await _attachedTransport();
    if (transport == null) return _noTransportPermission;
    final answer = await transport.requestPermission();
    if (answer == DwPushPermission.granted) await _fetchToken();
    return answer;
  }

  /// The permission as it stands, without asking. Bounded by
  /// [permissionDeadline] both for the transport to attach and, once it has,
  /// for its own answer — nobody is waiting on a dialog here, so neither
  /// wait can be excused the way [requestPermission]'s platform call is.
  Future<DwPushPermission> permission() async {
    final transport = await _attachedTransport();
    if (transport == null) return _noTransportPermission;
    return transport.permission().timeout(
      permissionDeadline,
      onTimeout: () => DwPushPermission.unanswered,
    );
  }

  /// The attached transport — `null` either because the background start
  /// decided none can run here, or because [permissionDeadline] passed
  /// before it decided anything. [_noTransportPermission] tells the two
  /// apart through [_attached] itself, which this leaves untouched.
  Future<DwPushTransportClient?> _attachedTransport() =>
      _attached.future.timeout(permissionDeadline, onTimeout: () => null);

  /// The status for [requestPermission] and [permission] when
  /// [_attachedTransport] returned no transport: [DwPushPermission.unsupported]
  /// once the background start has actually decided so — including a
  /// transport whose `attach` threw, which completes [_attached] with `null`
  /// right away — [DwPushPermission.unanswered] while it is still deciding
  /// and [permissionDeadline] was merely given up on.
  DwPushPermission get _noTransportPermission => _attached.isCompleted
      ? DwPushPermission.unsupported
      : DwPushPermission.unanswered;

  /// The user turned notifications off in the app: removes this device's
  /// registration for the signed-in account and registers nothing until
  /// [resume]. The choice is the app's to keep ([isEnabled]).
  Future<DwCallResult<void>?> pause() async {
    _chosen = true;
    _paused = true;
    _cancelRegistrationRetry();
    final token = _token;
    if (token == null || _core.client.accountId == null) return null;
    final result = await _core.client.command(
      DwUnregisterPushToken(token: token),
    );
    if (result is DwCallOk<void>) _registered = null;
    return result;
  }

  bool _paused = false;

  /// Whether the app called [pause] or [resume] — then [isEnabled], asked in
  /// the background, no longer decides.
  bool _chosen = false;

  /// Registers again after [pause].
  Future<void> resume() async {
    _chosen = true;
    _paused = false;
    await _sync();
  }

  Future<void> dispose() async {
    _disposed = true;
    _cancelRegistrationRetry();
    await _reachability?.cancel();
    await _accounts?.cancel();
    await _transport?.detach();
    await _opened.close();
    await _received.close();
  }

  Future<DwPushTransportClient?> _select() async {
    for (final candidate in transports) {
      if (!candidate.isSupportedPlatform) continue;
      final name = '${candidate.transport.name}.isAvailable';
      if (await _answer(name, candidate.isAvailable)) return candidate;
    }
    return null;
  }

  Future<void> _fetchToken() => _tokenFetch ??= _readToken().whenComplete(() {
    _tokenFetch = null;
  });

  void _recordToken(DwOperationPhase phase) {
    final id = _delayedId;
    if (id == null || _disposed) return;
    _core.client.recordOperation(
      DwOperationSignal('PushTokenRegistration', id, phase),
    );
    if (phase != DwOperationPhase.waiting) {
      _delayedId = null;
      _delayedToken = null;
    }
  }

  Future<void> _readToken() async {
    final transport = _transport;
    if (transport == null) return;
    final tokenBeforeRead = _token;
    final watch = Timer(reportUnansweredAfter, () {
      if (_disposed || _delayedId != null || _token != tokenBeforeRead) return;
      _delayedId = _core.client.newOperationId();
      _recordToken(DwOperationPhase.waiting);
    });
    try {
      final token = await transport.token();
      // A refresh delivered while this read was pending is newer.
      if (_disposed || _token != tokenBeforeRead) return;
      if (token == null || token.isEmpty) {
        _recordToken(DwOperationPhase.unanswered);
        return;
      }
      if (_accountId != null && _registered == (_accountId, token)) {
        _recordToken(DwOperationPhase.recovered);
      }
      _onToken(token);
      await _sync();
    } catch (_) {
      _recordToken(DwOperationPhase.failed);
      rethrow;
    } finally {
      watch.cancel();
    }
  }

  void _onToken(String token) {
    if (_disposed) return;
    if (token == _token) {
      if (_delayedId != null) _delayedToken = token;
      return;
    }
    if (_delayedId != null && _delayedToken != null && _delayedToken != token) {
      // The old token never received confirmation. Track its replacement
      // independently so a late reply cannot close the wrong attempt.
      _recordToken(DwOperationPhase.unanswered);
      _delayedId = _core.client.newOperationId();
      _recordToken(DwOperationPhase.waiting);
    }
    if (_delayedId != null) _delayedToken = token;
    _cancelRegistrationRetry(abandonWait: false);
    _token = token;
    unawaited(_sync());
  }

  /// A retry belongs to one (account, token) pair: a sign-out, an account
  /// change, a pause or disposal abandons it together with its open wait — a
  /// wait nobody is left to finish is not a failure to report.
  void _cancelRegistrationRetry({bool abandonWait = true}) {
    _registrationRetry?.cancel();
    _registrationRetry = null;
    _registrationRetries = 0;
    _registrationGeneration++;
    if (abandonWait) {
      _delayedId = null;
      _delayedToken = null;
    }
  }

  /// The registration's answer was lost: keep the attempt open and try the
  /// same pair again after a growing pause, a bounded number of times.
  void _scheduleRegistrationRetry() {
    if (_disposed || _registrationRetry != null) return;
    if (_registrationRetries >= registrationRetryDelays.length) {
      _registrationRetries = 0;
      _recordToken(DwOperationPhase.failed);
      return;
    }
    final delay = registrationRetryDelays[_registrationRetries++];
    _registrationRetry = Timer(delay, () {
      _registrationRetry = null;
      unawaited(_sync());
    });
  }

  /// Registers the current (account, token) pair unless it already is. One
  /// call at a time; a change that arrives during a call is caught up after
  /// it.
  Future<void> _sync() async {
    if (_registering || _paused || _disposed) return;
    final accountId = _accountId;
    final token = _token;
    final transport = _transport;
    if (accountId == null || token == null || transport == null) return;
    if (_registered == (accountId, token)) return;
    final generation = _registrationGeneration;
    _registering = true;
    try {
      final result = await _core.client.command(
        DwRegisterPushToken(
          transport: transport.transport,
          token: token,
          platform: platform ?? _currentPlatform(),
        ),
      );
      if (generation != _registrationGeneration) return;
      switch (result) {
        case DwCallOk():
          // The pair the call was made for, whatever changed meanwhile.
          _registrationRetry?.cancel();
          _registrationRetry = null;
          _registrationRetries = 0;
          _registered = (accountId, token);
          if (_delayedToken == token && _accountId == accountId) {
            _recordToken(DwOperationPhase.recovered);
          }
        case DwNotAuthenticated():
          break; // Signed out meanwhile; the next sign-in registers.
        case DwCallRefused(:final refusal):
          if (_delayedToken == token) _recordToken(DwOperationPhase.failed);
          _core.handleError(
            DwRefusalException(refusal),
            StackTrace.current,
            source: DwErrorSource.client,
          );
        case DwCallFailed(:final incidentId):
          if (_delayedToken == token) _recordToken(DwOperationPhase.failed);
          _core.handleError(
            DwFailedException(incidentId, call: 'DwRegisterPushToken'),
            StackTrace.current,
            source: DwErrorSource.client,
          );
      }
    } on DwTimeoutException {
      // The answer was lost past the call deadline, not refused: the same
      // pair is tried again, and the open wait closes with its outcome.
      if (generation == _registrationGeneration) {
        if (_delayedId == null) {
          _delayedId = _core.client.newOperationId();
          _delayedToken = token;
          _recordToken(DwOperationPhase.waiting);
        }
        _scheduleRegistrationRetry();
      }
    } catch (error, stackTrace) {
      if (generation == _registrationGeneration) {
        _recordToken(DwOperationPhase.failed);
        _core.handleError(error, stackTrace, source: DwErrorSource.client);
      }
    } finally {
      _registering = false;
      if (generation != _registrationGeneration) await _sync();
    }
  }

  void _onOpened(Map<Object?, Object?> data, DwPushOpenSource source) {
    final read = _read(data);
    final opened = DwPushOpened(
      source: source,
      payload: read.payload,
      link: read.link,
    );
    if (_opened.hasListener) {
      _opened.add(opened);
    } else {
      _pendingOpens.add(opened);
    }
  }

  void _flushOpens() {
    final pending = List.of(_pendingOpens);
    _pendingOpens.clear();
    // After the listener's `listen` returns, so it is attached to receive.
    scheduleMicrotask(() => pending.forEach(_opened.add));
  }

  void _onReceived(String? title, String? body, Map<Object?, Object?> data) {
    final read = _read(data);
    _received.add(
      DwPushReceived(
        title: title ?? data[DwPushData.titleKey] as String?,
        body: body ?? data[DwPushData.bodyKey] as String?,
        payload: read.payload,
        link: read.link,
      ),
    );
  }

  /// The payload and link of [data]. A payload this build cannot read — a
  /// newer server's class — is reported, and the link still opens.
  DwPushData _read(Map<Object?, Object?> data) {
    try {
      return DwPushData.fromWire(data, _core.client.protocol);
    } on FormatException catch (error, stackTrace) {
      _core.handleError(error, stackTrace, source: DwErrorSource.client);
      final link = data[DwPushData.linkKey];
      return DwPushData(link: link is String && link.isNotEmpty ? link : null);
    }
  }

  static DwPushPlatform _currentPlatform() {
    if (kIsWeb) return DwPushPlatform.web;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => DwPushPlatform.android,
      TargetPlatform.iOS => DwPushPlatform.ios,
      TargetPlatform.macOS => DwPushPlatform.macos,
      _ => DwPushPlatform.other,
    };
  }
}

/// `dw.plugins.push`.
extension DwPushAccess on DwPluginRegistry {
  DwPush get push => of<DwPush>();
}

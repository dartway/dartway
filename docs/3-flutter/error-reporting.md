# Where does an error in the app go, and what does the report carry?

A web stack trace is minified noise — `main.js` all the way down — and a mobile one names a widget
three layers below the cause. What makes an error report from a running app actionable is **the state
of the app when it happened**: the route, the features on screen, the action that was pressed, the
call that failed, the build and the account.

So every error the framework intercepts goes through one pipeline, and arrives at one hook the app
owns, carrying that state.

This page is the app side. Failures on the server — incidents, their ids, alert sinks — are
[alerts](../4-server/alerts.md).

## One pipeline

Every interception point calls `dw.handleError(error, stackTrace, source: ...)`, which captures a
context snapshot and dispatches a `DwErrorReport`. `DwErrorSource` names where it was caught:

| `DwErrorSource` | Caught by |
|---|---|
| `zone` | `DwAppRunner`'s global handlers — `FlutterError.onError` and the platform dispatcher's `onError` — for anything uncaught, and an app initializer that threw at start. |
| `uiAction` | `dw.action`, for a callback that threw or a result that was not a success. |
| `asyncBuild` | a read's failed branch — `DwReadBuilder`, `DwPagedListView`, `DwWindowListView` — once per failure; never a refusal, a signed-out read or an unreachable server. |
| `client` | the data client, with no caller to throw to: a server answer it could not read, a request's `onUpdate` that threw, a channel the server does not declare, a sign-out that did not revoke the key; and `dw.uploader()` for an upload failure worth an operator's attention. |
| `manual` | an explicit `dw.handleError(...)` from app code — and a plugin whose `init` failed with `blocksStartup` false. |
| `failedCall` | declared, and not used by the framework's own interception points today. |

A report is dispatched to **`DwFlutterConfig.onErrorReport`** when it is set. Without an override, `DwFlutterCore` uses its built-in persistent reporter and sends the report to the app server. A no-op callback explicitly opts out.

Set `DwFlutterConfig.uiActionFailedText` to the localized message shown when a
`uiAction` throws, so the person who pressed the button is not left without feedback.

## What a report carries

`DwErrorReport`:

- `error`, `stackTrace`, `source`;
- `label` — what failed, for any source: for `uiAction` the action's `label`, else its
  `onErrorNotification`, else its `onSuccessNotification`; for others what `handleError(label:)` named. Give an action an explicit `label` when its texts are generic: twelve reports
  labelled "Saved" say nothing;
- `failedCall` — the wire name of the request or command that failed, when the error names one
  (`DwFailedException.call`);
- `context` — a `DwErrorContextSnapshot`:

| Field | Filled from |
|---|---|
| `platform` | Flutter: `android`, `ios`, `macos`, …; `web/android`, `web/ios`, … on the web. |
| `appVersion` | `DwFlutterConfig.appVersion`. |
| `route` | the route source the app registered (below); `null` without one. |
| `featureIds` | the ids of the `DwFeatureWidget` widgets mounted on screen at that moment — see [features and specs](features-and-specs.md#where-the-spec-goes). |
| `entries` | app-defined entries. `DwFlutterCore` registers `account` — the signed-in account id — itself. |

## Making the context rich

The framework has no access to the app's router, so the app registers a lazy route source once. From
`example/dartway_example_flutter/lib/core/router/router.dart`:

```dart
dw.errorContext.registerRouteSource(() {
  final configuration = router.router.routerDelegate.currentConfiguration;
  return configuration.isEmpty ? '/' : configuration.uri.path;
});
```

Custom entries join every report: `dw.errorContext.set('tenant', 'acme')` for a value, or
`dw.errorContext.register('cart', () => cart.id)` for one read at the moment of the error (`null` leaves
it out). Every source runs guarded: a provider that throws is skipped, and can never break error
reporting itself.

## Delivery, offline queue and opt-out

The default reporter persists reports through the app's `DwKeyValueStorePlugin` before sending them.
At most 50 different reports are retained and the oldest drops first. Repetitions with the same error
type and first stack frame are one entry with a count. The queue survives a restart and is retried at
startup, after a successful server call, and when the app resumes.

There is not yet a direct “connectivity back” trigger. Bounded retry timers cover an offline queue;
network reachability notifications are tracked separately in [dartway#692](https://github.com/dartway/dartway/issues/692).

The public ingestion endpoint accepts anonymous startup failures. It caps the body and every field and
rate-limits both device id and peer IP. An authenticated request derives its account from the session;
report content is untrusted and remains plain text. Accepted reports become `DwServerIncident`s and use
the server's existing alert ceilings, durable outbox, and coalescing.

Set `onErrorReport` to replace the built-in reporter. For example, a no-op explicitly opts out:

```dart
DwFlutterConfig(
  onErrorReport: (_) {},
  // ...
)
```

A custom callback owns the complete policy. Refusals and expired authentication still reach it, so a
callback should normally ignore those expected answers rather than alerting on them.

## Related

- [Actions and refusal texts](actions-and-refusal-texts.md) — what an action shows before it reports.
- [Flutter core](flutter-core.md) — `DwFlutterConfig` and `DwAppRunner`.
- [Alerts](../4-server/alerts.md) — the server's side of failures.

## Four outcomes of one call — and who hears about it

A call to the server ends in one of four ways, and each has one owner: the person, the
operation, Studio, or Telegram. The same table is what the Studio's incident policy and the
project's alert routes implement; the checks named in the last column keep it true.

| Outcome | What the person sees | What the app keeps doing | What Studio records | When Telegram speaks |
|---|---|---|---|---|
| **A. Expected refusal.** The server answered a refusal the contract knows (`DwCallRefused`, `dw.notFound`, a signed-out call) with its own hint. | The refusal's text; what was typed stays for correcting. | The action ends as a refusal, the read shows its refused branch; nothing is retried. | Nothing: a refusal is an answer, not an incident. | Never. |
| **B. No answer.** Transport failure, timeout, API or proxy unreachable (`DwTimeoutException`, `DwOperationOutcome.unanswered`); a proxy's 502/504 without an incident id belongs here too. | The operation's own waiting: a retry, a send queued for later, "reconnecting" while the live socket is down. | The client records the technical outcome; the operation decides the behaviour. API reachability is probed independently of the live socket, shared by concurrent failures and rate-limited. | Quiet: one availability group per operation (`waiting`, `recovered`, `unanswered`); a recovered wait closes the same group and is no defect. Never a server incident, never merged with one by text. | Only en masse: `STUDIO_INCIDENT_AVAILABILITY_THRESHOLD` availability occurrences in a 15-minute window make one digest (default 10). |
| **C. Unexpected server failure.** `500` with an `incidentId` (`DwCallFailed`). | A generic failure text carrying the id to quote. | The client adds its context to the same incident: the report `dw.evidence.<incidentId>`. | The server incident with its stack, plus the linked client evidence in either arrival order: one card. | One first notification; repeats as one digest per window; a repeat on a fixed or newer build is a regression alert. |
| **D. Unreadable answer.** The contract or a decoder failed on the reply (`DwProtocolException`, `DwOperationOutcome.contractFailure`). | A generic failure text. | The client reports a contract failure: operation, exception type, stack, app version — never the raw body. | A client defect group by operation, type and frame. | Once per group: defects alert on the first occurrence, then digest. |

Not every `4xx` is outcome A: only a refusal the contract recognises is; an unknown status or
malformed body is outcome D. A protocol failure's report names the call, the HTTP status, the cause
type and the parse position, and never quotes the answer it failed to read — neither in the persisted
queue nor on the wire. Outcome B is never promoted to C — the client cannot invent a server
exception, and the Studio groups availability by operation name, not by message text.

The checks behind the rows: `packages/dartway_client/test/calls_test.dart` and
`api_reachability_test.dart` (A, B, D on the client: refused is observed and never reported, a wait
and its outcome share one id, concurrent failures share one probe); `packages/dartway_core_server/test/client_error_endpoint_test.dart`
(the server accepts the report, old clients included); the Studio's `incidents_acceptance_test.dart`,
`incidents_threshold_acceptance_test.dart` and `logic/incident_identity_test.dart` (linking in either
order, the availability threshold boundary, stable grouping).

## Operation outcomes and connectivity

`dw.client.operations` reports the typed outcome and duration of each one-shot
request or command. An expected refusal stays in the action that can explain it.
A failed server response carries its incident ID. A reply the app cannot decode
is a client contract failure. An unanswered command has an unknown result.
Use a business identifier to look up its result before repeating it.

`dw.client.apiReachabilityStream` replays the last observation of the HTTP API.
On transport failure the default transport probes GET /dw/health independently
of the failed operation. Concurrent requests share a probe. A newer decoded API
reply takes precedence. A custom transport can implement `DwHealthTransport`.
The live connection status describes realtime subscriptions separately.

Framework reports mark a transport wait and its terminal outcome with one random
operation ID. A late push token is recovered once the server accepts its
registration; a registration whose answer was lost is retried with a growing pause
(`DwPush.registrationRetryDelays`) and at once when the API is reachable again, and
the same attempt closes as recovered — or as failed once the retries are spent.
Neither credentials nor the device token are part of these IDs.

When the platform replaces a token awaiting registration, its old attempt ends as
`unanswered`. The replacement has its own operation ID and registration outcome.

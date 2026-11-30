# Changelog

## Unreleased

- Forward validated operation and server incident references from client diagnostics.

## 0.26.0

- Refuse the forward-compatible `DwIdentifierKind.unknown` on every identifier
  input path before project normalization (#716).
- Add optional per-peer `DwHttpRoute` rate limits, enforced before
  authentication and body reading with the same trusted-proxy resolution and
  429 refusal as registered-call quotas (#719).

- Keep counting calls, errors and exact maximum response time when a rewound
  clock revisits a closed metrics bucket, without changing its finalized
  percentiles or throwing from the call (#713).

- Add day-stable `DwFileService.readLink` URLs with a 48-hour signature and
  private, immutable one-day browser caching (#704).

## 0.25.0

- Alerts now use a leased PostgreSQL outbox with retry and persisted signature
  coalescing. Add the JSON-contract `DwHttpAlertSink`, Telegram proxy support,
  and environment-only sink configuration (#682). Projects wire `alerts:`, `alertProject:` and
  `alertEnvironment:` and deliver the sink's deploy secrets; without them
  incidents reach only the server log. See the
  [migration note](../../docs/migrations/2026-10-30-alert-outbox.md). HTTP deliveries distinguish
  incidents from repeat follow-ups, bound diagnostic text, and require TLS off
  the local host; Telegram failures keep bot and proxy credentials out of logs
  and persisted retry errors.

- Add authenticated, one-hour in-memory endpoint counters for Studio, with
  minute calls, errors and bounded-sample response-time percentiles, a current
  due-and-unclaimed/failed job-queue snapshot, exact retained coverage and
  configured key-action names (#685).

- Keep the first administrator's phone or e-mail out of startup logs and
  configuration refusals; the success line now identifies only the account
  and identifier kind (#698).

- Flutter errors now use a guarded ingestion endpoint with server-derived
  signatures, peer/device limits, a client-only enqueue budget, and delivery
  priority that reserves at least half of the ceiling for server incidents
  (#683). Client signatures coalesce across accounts in authenticated and
  anonymous namespaces, and device occurrence counts survive outbox
  coalescing. Malformed bodies consume the peer quota before parsing, incident
  locations are control-character safe, and signatures remain index-safe.

- Add optional `DwAuthConfig.beforeCodeSignIn`: transactional admission before
  every code-authenticated session, including existing accounts. Refusal rolls
  back ticket consumption and new-account creation. No wire or schema change.

## 0.24.0

- Advance with the core family for typed ORM relations.

## 0.23.0

### Breaking changes

- **BREAKING (source):** `DwCallContext.process` is a new abstract getter.
  Custom context implementations must delegate it to the server context; use
  `DwTestServer` for tests. See `docs/migrations/2026-10-21-external-process-seam.md`.

- Custom `DwServerLogger` implementations now declare `isEnabled(DwLogLevel)`;
  call timing checks the selected level before building its line (#645).
  See the [migration note](../../docs/migrations/2026-10-21-deploy-side-by-side-and-stats.md).

### Changes

- `request.readWhole((limit) => repo.find(limit: limit))` keeps the normal
  list read bounded at `maxItems + 1`. Overflow throws before a second read in
  strict mode; production re-reads once without a limit and warns with the
  whole answer's true count and size. Use this instead of passing `fetchLimit`
  directly, which silently truncated production answers (#644).

- A `list` handler answering more items than its request's `maxItems` is never
  cut short. With `DwServerSettings.strictBounds` the call fails, naming the
  request and the count; `DwTestServer` is always strict, and a development
  server is through `DW_STRICT_BOUNDS=true` (`DwServerEnvironment.strictBounds`),
  which the skeleton sets in `deploy/config.yaml > local`. Otherwise — production —
  the whole list is served and a warning names the request, the count and the
  response size, once per request per `boundWarningInterval` (an hour) (#644).
- A call response above `DwServerSettings.largeResponseBytes` (256 KiB) is logged
  as a warning with the call's name, once per call per `boundWarningInterval`.
- A project test whose list handler answers past the bound now fails; see the
  [migration note](../../docs/migrations/2026-10-21-bounded-lists.md).

- Add recorded HTTP and external-command seams with offline replay, redaction and opt-in shape drift verification (#638). Redaction matches exact case-insensitive names, masks only strings and supports
  cassette-specific additions and exemptions. Automatic substring removal uses only
  request headers, query parameters and form fields with values of at least eight
  characters; response identifiers, booleans and numbers remain intact.
- Verify HTTP status, body shape and content-type without comparing other response
  headers. HTTP 403/429 reports "could not verify" for runner access/rate limits.
- Every HTTP call is timed: one line with its wire name, status, milliseconds
  and answer size, at debug; a call slower than the new
  `DwServerSettings.slowCallThreshold` (default 1 s) is the same line as a
  warning when that level is enabled (#645).
- Answer uncaught `DwStaleState` as `dw.conflict` (HTTP 409) without an incident (#639).
- The family moves in lockstep with ORM state columns (#639).

## 0.22.0

### Breaking changes

- **BREAKING (source):** `DwIdentifierChangeCause` adds `updated` for trusted
  edits; exhaustive identifier hooks must handle the new cause.

### Changes

- Add `DwOutboundHttp.network` for standalone tools using the same bounded,
  safely logged HTTP client as server contexts. Tools close their owned client;
  borrowed context and fake clients reject `close` (#444).
- A zero auth `resendDelay` no longer refuses a repeated code request when
  the previous ticket's timestamp is ahead of the current clock reading.
  Positive resend delays and per-identifier request-window quotas still apply (#586).
- Outbound transport failure diagnostics discard arbitrary provider/client causes, which may
  contain credentials or bearer links. Logs, exception strings and incident errors retain safe
  categories; framework-owned timeout and response-size limits remain informative.
- Auth request transactions recheck canonical idempotency before ticket writes, including
  duplicates arriving before commit. Cleanup retains tickets through stored expiry and rate history.
- Identifier attach links: project-configured per kind, 128-bit hash-only single-use tickets,
  latest-request-only across destinations, and anonymous confirmation without changing sessions.
  Invalid/expired/used/occupied links share `dw.invalid` on `token`; success is not replayed.
- Add trusted `DwAccountService.updateIdentifiers` batch phone/e-mail edits with
  keep/set/clear, stable identities, unchanged sessions and a transactional
  `beforeChange` project callback. All identity writes precede `updated` hooks;
  conflicts and removal of the final login method refuse atomically (the
  latter as `dw.invalid` on the composite `identifiers` field).
- Fix account-deletion races: queued identifier-code requests refuse a deleted
  caller instead of inserting an orphan ticket, and queued key issuance reports
  a missing account instead of an FK incident (#591).
- Serialize identity membership per account before identifier/ticket/project
  locks across edits, confirmations, sign-in, moves, removals and deletion.
  Optimistic owner changes use the existing bounded serialization retry policy;
  bare-database services also retry top-level conflicts at most three times.
- Add optional `DwCallRateLimit` per registered HTTP call type, bounded peer
  state, explicit trusted proxy CIDRs and pre-body 429/Retry-After refusals.
  Invalid declarations fail before migrations, including quotas behind an
  ingress without trusted networks. Forwarded client prefixes cannot select
  the peer; quotas are independent per process.
- `DwServerEnvironment` reads native ingress declarations and `KAMAL_VERSION`;
  wiring `DwServerSettings.deploymentVersion` adds no-store revision ETags to
  GET/HEAD health endpoints, without changing the app wire protocol.
- `GET /dw/health` and `HEAD /dw/health` use the same database health check
  as `/health`, so the app host can forward only `/dw/`; `POST /dw/health`
  remains a DTO call (#576).
- Nothing changed here; the family moves in lockstep with `dartway_core_shared` (#521).
- `DwFileStorageSetup.provision` sets bucket policies, GET/PUT CORS for explicit
  `allowedOrigins`, and the visibility probe object in both buckets, so outside
  checks work with `verifyBuckets: false`. CORS writes carry `Content-MD5`;
  omitting origins leaves CORS untouched. A storage answering `501 NotImplemented`
  logs an endpoint/bucket warning and continues; other errors stop provisioning.
  The CORS rule belongs to the server package (#530).

## 0.21.0

### Breaking changes

- **BREAKING (schema):** a session key's `last_used_at` is `NULL` until its first use, and the first
  use is always written, whatever `DwAuthConfig.keyTouchInterval` says; later uses are throttled as
  before. Framework migration `20261009_000003_dw_auth_key_last_used` drops the column's `NOT NULL`
  and default and sets `NULL` on every key whose `last_used_at` still equals its `created_at`
  (dartway/dartway#397).

- **BREAKING (schema):** `dw_stored_file` no longer records a bucket. A file's bucket is the one
  the configuration names for its visibility, resolved at every link, read, deletion and cleanup, so
  a storage moved to other buckets or another storage serves every existing file once its objects
  are copied under the same keys. A public file's URL is always `publicBaseUrl` plus its key; a row
  whose visibility has no configured bucket fails as an incident naming the variable. Framework
  migration `20261009_000002_dw_stored_file_bucket_from_config` drops the column and stops while
  one visibility's rows name more than one bucket, with the statement to run once they are in one
  (dartway/dartway#369).

- Sign-in code requests accept an optional project-defined `deliveryHint`. The server validates it
  against `DwAuthConfig.allowedDeliveryHints` and auth hooks read `ctx.deliveryHint`, with unchanged
  callback signatures and identifier cooldown, request-window and idempotency rules. Null retains
  the project default. **BREAKING (wire): protocol 3 refuses clients compiled against protocol 2
  with `426`; rebuild and deploy the client and server together.** No auth callback edit is required.

- **Seeds are startup steps: `DwSeedRows(name, table: <Row>.tableDef, key:, rows:)`**
  (dartway/dartway#388). At every start, before the port opens, a declared row missing from its
  table is inserted, a changed one is written over the stored row with the same key (keeping its
  id), an unchanged one is not touched and a row the declaration drops is left alone. A nullable or
  non-unique key and two declared rows with one key refuse the start. **`DwServerFeature(startup:
  [...])`**: a feature declares its own steps, run after the server's.

- **`ctx.settings` (`DwSettingsStore`): the app's settings as one typed data object** (#388, #394).
  `read<S>()` answers the stored value or the object's defaults, never `null`; `save(value)` is one
  upsert; `update<S>(change)` locks the one row between the read and the write. Stored in the new
  framework table `dw_setting` as the wire JSON — only what differs from the defaults. Reading is
  per field: a stored field that no longer decodes reads as its default and is logged once, so a
  read never fails over what is stored. **New framework migration `20260930_000000_dw_setting`**,
  applied at the next start.

- **`m.carrySettings(area, fromSql:)`** (`DwSettingsMigration` on `DwMigrationContext`): the
  migration that drops a project's own settings table merges its values into `dw_setting`.

- Migration note: `docs/migrations/2026-09-30-seeds-settings-patches.md`.

- **BREAKING (re-exported from `dartway_orm`): a row's `id` is `int`; inserts take the generated
  draft `New<Entity>Row`** (dartway/dartway#384). Nothing of the server's own changed: the
  framework's `dw_*` tables are written in SQL, not through row classes.

- **BREAKING: the environment is read one way — typed, once, at start** (dartway/dartway#386,
  D-111). `DwEnvironmentReader.read(variables, (read) => …)` builds a project's `AppEnvironment` in
  `lib/src/core/environment.dart` with `read.required`, `optional`, `integer`, `flag`, `list` and
  `report`, and throws `DwEnvironmentException` listing **every** missing and malformed variable
  once the object is built; a text value is never repeated, a number or flag read with
  `secret: true` neither. `DwServerEnvironment.read(read, defaultPublicBucket:,
  defaultPrivateBucket:)` is the framework's own variables — `DW_DATABASE_*`, `DW_STORAGE_*` with
  the development defaults the skeleton used to compute in `AppFiles.storageConfig`,
  `DW_STORAGE_PROVISION`, `PORT`, `DW_ALLOWED_ORIGINS` — so `bin/server.dart` parses nothing by
  hand. It also reads `DW_ADMIN_IDENTIFIER` (`adminIdentifier`) and `DW_MIGRATE_ONLY`
  (`migrateOnly`), so the local overlay reaches both (dartway/dartway#402): **BREAKING**,
  `DwFirstAdministrator` takes a required `identifier:` instead of reading `Platform.environment`
  (`variable:`, `environment:` and `defaultVariable` are gone), and `DwAppServer.start({required bool
  migrateOnly})` replaces
  its own read of `DW_MIGRATE_ONLY` (`DwAppServer.migrateOnlyVariable` moved to
  `DwServerEnvironment`). `DwFileStorageConfig` no longer repeats the user info of a URL in a
  problem. `AppFiles.storageConfig` is gone from the template. Migration note: `docs/migrations/2026-09-29-environment-and-outbound-http.md`.

- **BREAKING: `ctx.http` — one outbound HTTP client, `DwOutboundHttp`, over `package:http`**
  (dartway/dartway#386, D-111). `get`/`post`/`put`/`patch`/`delete`/`send`, a body as `json:` or
  `body:` (text, bytes, a form map); the whole exchange bounded by the new
  `DwServerSettings.outboundTimeout` (30 s) or the call's `timeout:`; every exchange logged through
  `ctx.log` by method, origin, status and time (never the user info, path, query, headers or body);
  only `http`/`https` URLs (`ArgumentError` otherwise); a body capped by the new
  `DwServerSettings.outboundMaxResponseBytes` (10 MiB) or the call's `maxResponseBytes:`; any status
  answered as a `DwOutboundResponse`, no answer thrown as `DwOutboundException` (`timedOut`).
  `DwCallContext` gains the abstract `http` — breaking for a class that implements it. In
  `testing.dart`, `DwFakeOutboundHttp`: every `DwTestServer` answers `ctx.http` from its own,
  `server.http`, which records requests, answers from `when(matches, respond)` rules (the last added
  first) and refuses anything unscripted with a `StateError` — a test server never reaches the
  network through `ctx.http`; `fake.client()` is a `DwOutboundHttp` over it for a unit test without
  a server. `dartway_core_server` now depends on `http` directly.

- **BREAKING: `ctx.now` — the server's clock — is the time, and `DwTestClock` sets it in tests
  (dartway/dartway#385, D-110).** `DwAppServer(clock:)` takes a `DwServerClock`
  (`DwServerClock.system` by default); every context reads it as `ctx.now` (UTC, read anew on each
  access) — handlers, jobs, routes, channel rules, startup steps, `runInContext`. The job queue runs
  by the same clock rather than the database's `now()`: a job's default `runAt`, whether it is due,
  its retry backoff, a non-transactional job's lease, `failed_at`, a recurring job's schedule, and
  `dw.cleanup`'s age of failed jobs. `DwServerClock.jumps` is the event a server wakes its job
  executor on; `DwTestClock(at)` (in `testing.dart`) is one implementation — it stands still until
  the test calls `advance`/`moveTo`, and each move is a jump, so a job due tomorrow is tested by
  moving the clock to tomorrow. While it stands, a retry or a recurring job's next run waits for the
  test to move it. `DwCallContext` gains abstract `now` and `callerUtcOffset`: a class implementing
  it (a test double) has to add them. Migration note:
  `docs/migrations/2026-09-29-server-clock-and-caller-offset.md`.

- **BREAKING: a provider identity (`google`, `apple`) is a first-class identity — `listIdentities`,
  `listIdentitiesOf`, `moveIdentities` and `removeIdentities` no longer throw `ArgumentError` the
  moment an account has one (dartway/dartway#355).** `DwIdentityInfo.kind`/`DwIdentifierChange.kind`
  are `DwIdentifierKind?`, `provider: String?` joined both; `DwAuthStore.identityOf` tells the two
  apart instead of assuming every stored `kind` is `phone`/`email`. `DwIdentifierChangeCause` gained
  `linked`. Migration note: `docs/migrations/2026-09-27-provider-identity-kind-nullable.md`.

- **BREAKING: `DwRouteContext` is gone — a route handler's `ctx` is typed `DwCallContext`
  directly.** Same type, same members, no signature or behaviour change; one way to name it, not
  two. Migration note: `docs/migrations/2026-09-25-route-context-typedef-removed.md`.

- **BREAKING: a server is its features. `DwAppServer(features: [...])` replaces `handlers:`, `channels:`, `jobs:` and `routes:`; each `DwServerFeature(name, handlers:, channels:, jobs:, routes:)` declares one area of the project** (D-093). `server.handlers`, `channels`, `jobs` and `routes` read them all together. A feature's name is its folder under `lib/src/` — lower-case, declared once, or the server does not start. Projects spread an area's pieces over the server's lists by hand, each in its own way; the dartway CLI now holds the layout this names. Migration note: `docs/migrations/2026-09-25-server-features.md`.

- **BREAKING: jobs are typed. `DwJobKind<P>(name, encode:, decode:)` is what a job is; `DwQueuedJob<P>(kind, handle: (ctx, P payload) …)` is how it runs; `ctx.jobs.enqueue(kind, payload)` replaces `enqueue(String name, Map payload)`** (D-092). The `DwJobDefinition(...)` constructor is gone; `DwJobKind.withoutPayload(name)` is a `DwJobKind<void>` enqueued with `null`. Every project spelled each payload as a map at every enqueue and cast it back in every handler (`payload['runId']! as int`), and named jobs by string constants in three conventions. Migration note: `docs/migrations/2026-09-25-typed-jobs.md`.

- **BREAKING: `DwAuthConfig.accountDeletion` is required — `DwAccountDeletion.byMember` answers `DwDeleteMyAccount`, `byOperator` refuses it `dw.forbidden`** (D-089). The framework used to answer the command in every project, and two of them learned it had gone live only when their pin moved; each switched it off by refusing inside `onAccountDeleting`, which refused the operator's own `ctx.accounts.deleteAccount` as well. Migration note: `docs/migrations/2026-09-24-account-deletion-choice.md`.

- **BREAKING: `DwAuthConfig.fixedCode` is gone; `generateCode` and `deliverCode` are independent, and `deliverCode` now runs after the ticket's transaction has committed** (#310, D-087). `generateCode(ctx, kind, identifier, accountId)` decides the code — `null` (the default) draws `codeLength` random digits, exported as `dwRandomCode`; `deliverCode(ctx, kind, identifier, code, accountId)` now runs **always**, whatever the code is, and decides for itself whether to send it. The framework used to infer "do not send" from "the code was not random" — a fixed code that also had to be sent (a default code out of a project's own settings, SMS turned on for it) could not be expressed without working around `deliverCode` entirely. Separately, `deliverCode` no longer runs inside the transaction that writes the ticket: a project's `deliverCode` is commonly an HTTP call to a provider, and running it under the identifier's advisory lock held a pooled connection for as long as the call took — one slow provider could exhaust the pool for the whole server. The ticket is written, and counted against the limit, before delivery runs; a `deliverCode` that throws or refuses no longer undoes it. Migration note: `docs/migrations/2026-09-24-generate-deliver-code-split.md`.

### Changes

- Boot on a newer migration chain after an image rollback, warning once per namespace about
  migrations applied by a newer release. Declared tables and columns are still checked (#527).

- Filter published objects and deletions in call responses and live updates by the client
  contract version and generated `since`; drop empty channels and suppress empty live messages.
  Protocols without a project contract version retain unfiltered delivery (#504).

- Every top-level `ctx.transaction` retries a deadlock (`40P01`) or a serialization failure, up to
  three attempts with the memo cleared between them — in routes, non-transactional commands, leased
  jobs, `runInContext` and startup steps, not only in transactional commands. A transactional
  queued job or a recurring job re-runs its handler in place before an attempt is spent or an alert
  raised. A savepoint never retries by itself; what a context published before the transaction
  survives a retry and is delivered once. A `ctx.transaction` body may therefore run up to three
  times (#378).

- A file link asked with `DwGetFileLink(download: true)` answers `Content-Disposition: attachment`
  with the file's name, and is always presigned and expiring — a public file's too, since its
  permanent URL cannot carry the disposition. Without the flag nothing changes (dartway/dartway#481).

- Test databases and storage buckets read optional `DW_TEST_RUN_ID` for run-scoped names,
  allowing CLI cleanup after interrupted suites; plain `dart test` naming is unchanged (#463).
  S3 requests support literal IPv6 loopback endpoints for explicit test servers; cleanup
  decodes listed keys including spaces and fails when deletion makes no progress.

- `DwAuthConfig.linkByVerifiedEmail` links both ways: an e-mail code sign-in to an address no `email`
  identity holds lands on the account whose provider identity's token proved that address verified,
  instead of making a second account — the `email` identity is attached verified,
  `onIdentifierChanged` runs (`DwIdentifierChangeCause.linked`, `kind` set) and `onAccountCreated`
  does not. Provider identities of two or more accounts proving one address make it ambiguous: a new
  account as before, and a logged warning. **New framework migration
  `20261009_000001_dw_identity_provider_email`**: `dw_identity.provider_email`, rewritten on every
  provider sign-in (the normalized verified address under the option, `NULL` otherwise), so it fills
  in for identities made before the option was on (dartway/dartway#373).

- **`DwAccessRule.resource` takes `visible:` — a row the caller may see but not act on is refused
  `dw.forbidden`** (dartway/dartway#387, D-112). When `allows` answers `false` and `visible` answers
  `true`, the refusal is `dw.forbidden` instead of `dw.notFound`; a missing row, and one `visible`
  does not admit, stay `dw.notFound`. Ends the second check a handler wrote in its body after the
  rule for "a message of my chat that someone else wrote". `allows` carries the whole permission;
  `visible` is not a gate, it only picks the refusal code. Additive; the recipe for moving inline
  owner checks into rules is `docs/migrations/2026-09-30-ownership-through-access-rules.md`. The rule's
  resource may be a record (`(MessageRow, ConversationMemberRow)`) for a row reached through its
  parent — documented, and now tested.

- **`ctx.callerUtcOffset` and `ctx.callerLocalTime`: the caller's UTC offset, carried by the
  framework.** A call's `Dw-Utc-Offset` header (whole minutes, within 18 hours) becomes
  `ctx.callerUtcOffset` on requests and commands. `ctx.callerLocalTime` is a `DwCallerLocalTime` —
  what the caller's clock reads now (`year`, `month`, `day`, `hour`, `minute`, `weekday`) and
  `startOfDayUtc`, the instant their day began; a reading, not a `DateTime`, so it cannot be stored
  or compared as an instant by mistake. Both are `null` when the header is absent and in contexts
  with no device behind them (jobs, routes, startup steps, subscription checks, `callAs`); a
  malformed header is a malformed call (`400`). An offset, not a time zone: nothing is stored.

- **Tests pin the caller's offset.** `DwTestServer.utcOffset` (`Duration.zero` by default) is what
  every `caller()` and `connectClient()` reports; `connectClient(utcOffset:)` names another, and a
  raw `DwTestCaller` with `utcOffset: null` or `headers: {DwHttpContract.utcOffsetHeader: null}`
  sends none.

- **`DwAppServer.handlers` and `.jobs` now include modules' calls and jobs, not just features'**
  (dartway/dartway#366, D-106). Before, both getters read `features` only, while `start` separately
  spliced in every module's handlers and jobs — so a project walking `server.handlers` for its own
  purposes (an access-matrix test, say) silently missed every call a `DwServerModule` answers
  (`DwAnalyticsModule`'s report/catalog/dashboards, `DwPushModule`'s). `channels` and `routes` are
  unaffected: `DwServerModule` exposes neither. Not breaking in type; the lists these getters return
  are simply more complete than before.

- **`DwAuthConfig.linkByVerifiedEmail`** (opt-in, default `false`): a provider identity's first
  sign-in whose token proves a verified e-mail matching an existing `email` identity attaches to
  that account instead of making a second one — `onIdentifierChanged` fires
  (`DwIdentifierChangeCause.linked`), `onExternalAccountCreated` does not
  (dartway/dartway#356). `DwAccountService.signInWithExternalIdentity` and the internal
  `dwEnsureExternalAccount` take the token's verified e-mail as an explicit `verifiedEmail:`
  parameter. Refuses to link when the matched account already holds a *different* identity of the
  same provider (the shape a lapsed custom domain re-registered by someone else would take).

- **`DwAppServer.callAs(call, token:, idempotencyKey:, page:)`** (D-091): a contract call answered inside the process as the session of `token`, through everything an HTTP call goes through after decoding — access, validation, idempotency, the transaction, publications — answering `DwCallResult<R>`. Studio's MCP door posted to its own port over loopback, carried the wire's headers by hand, and claimed a build number to pass the app-version gate.

- **`DwAccessRule.resource<C, R>(load:, allows:)` and `ctx.accessed<R>()`** (D-090): the access rule that reads the row a call names, decides whether the caller may reach it, and hands it to the handler. Absent and not the caller's are both `dw.notFound`. It replaces `signedIn` with the ownership check written inline — 132 handlers of one project, and three diverging answers there to "is this person in this chat". A rule written for another call class fails the startup, as `check` does.

- **`testing.dart` carries what every project's harness copied from the skeleton**: `DwCountingTransport` (real HTTP, posts counted per wire name, the last answer kept), `DwRecordingConnector` (the real live socket, every frame kept — `updatesOn`, `refusalsOf`, `closuresOf` a channel) and `dwWaitUntil(condition, reason:)`, the polling wait that throws a `TimeoutException` naming its reason. u90, Molodey and Studio each carried a copy, and the copies drifted.

- **Internal: a duplicate send of the same idempotency key, arriving while `deliverCode` is still running, now replays the ticket its own transaction already committed instead of re-running `_requestCode` and meeting its own resend-delay refusal.** Not a new public API — a slow delivery used to leave a window where a duplicate send re-ran `_requestCode`, hit the ticket's own resend-delay refusal, and that refusal's `dw_command_outcome` row raced the real answer's — whichever finished writing first stood forever, so a client retrying with the same key could get stuck reading "too many requests" for a code that had, in fact, gone out. `_requestCode` now records the ticket from inside its own transaction, before `deliverCode` runs, through an internal hook (`DwRuntimeContext.recordProvisionalOutcome`) no project handler can reach. If the handler then throws once that row exists: a refusal upserts it into a refused outcome (a plain update would miss a row that itself rolled back with a transaction the handler's post-write work still threw inside of); anything else removes it (an incident is never stored under the idempotency key at all, so a later resend runs the handler again — and meets the ticket's own resend-delay refusal, correctly, since the ticket is real either way).

- **A refusal from `_validate` or `_check` is no longer stored under the idempotency key.** Both moved out of the transaction/try they used to run inside, as part of the above; a validation or access-check refusal is a pure function of the call's own input, so a replay refuses identically anyway — but a project reading `dw_command_outcome` directly (nothing in this repository does) would no longer find a row for one. Transactional commands: only `_validate`'s refusal is affected — `_check` still runs, and is still recorded, inside the transaction.

## 0.20.0

- First publication of the rewrite to pub.dev.

## 0.20.0-dev.4

- **BREAKING: `DwServerSettings.minAppBuild` is gone** (#296, D-084). A server compares the client's contract version with its protocol's, by breaking line; the minimum is raised in the pull request that breaks the contract, never in an environment (`DW_MIN_APP_BUILD`). `DwTestServer` sends its protocol's contract version; `liveEndpointWith(contract:, withoutContract:)` names another. Migration note: `docs/migrations/2026-09-24-contract-version.md`.

## 0.20.0-dev.3

- Nothing changed here; the family moves in lockstep with `dartway_core_flutter`.

## 0.20.0-dev.2

- **`ctx.files.describe(fileIds)`** (#285): what the confirmed files among the ids are, as `DwStoredFile`s — name, size, content type, purpose, a public file's URL — in one query. A screen listing what rows hold read `dw_stored_file` with SQL for it, bound to columns that are the framework's. `delete` now says it is also how a confirmed file nothing references is let go of.
- **`DwFirstAdministrator.kindOf` defaults to `DwIdentifierKind.of`** (#283), the same rule, now shared.
- **`DwAppServer(startup: [...])` — work done at every start, after the migrations and before the port opens** (D-079). A `DwStartupStep` runs in a background context and one transaction (`ctx.db`, `ctx.accounts`, `ctx.publish`, `ctx.jobs`), states its configuration problems to `validate()` before anything opens, and stops the start when it throws — in a deployment, with the previous server still serving. `DwFirstAdministrator` is the case every project has: it brings the account named by `DW_ADMIN_IDENTIFIER` (was `APP_BOOTSTRAP_ADMIN`, and the name is now the framework's) into existence and hands it to the project's `grant`, which gives its own admin role. Every project used to carry its own sixty lines of this and call them by hand after `start()`.
- **`DwLocalEnvironment.overlay(Platform.environment)`** (D-078): a project's entry points read `deploy/config.yaml > local` (committed: the development database and storage the team shares) and `deploy/secrets.yaml > local` (git-ignored: what is this developer's own) into their environment, in one visible line. A real environment variable still wins, and a deployed server has neither file — `.dockerignore` keeps `deploy/` out of every image — so the deployed path is unchanged. It ends the block of `DW_DATABASE_*` that every project copied into a launch configuration, a README and a shell profile. It costs `yaml` as a dependency: the parser is carried into a production binary that never calls it.

## 0.20.0-dev.1

The rewrite (see docs/1.0/DECISIONS.md).

- **A call that takes the `unknown` of an open enum to a write is answered `dw.updateRequired`** (D-071, #274). It used to leave the guard's throw to the generic catch: a 500 with an incident id for the caller and an alert for the operator, on an input the framework refuses on purpose. The build sending `unknown` back is older than the data it is writing and cannot correct its input, only update. Outside a call — a job, a module, a subscription — the same throw is still a failure.
- **The seam for external sign-in** (D-073, in progress): `DwAccountService.signInWithExternalIdentity(provider:, subject:)` signs in — or creates — the account of an identity a provider proved, with `DwAuthConfig.onExternalAccountCreated` for the project's row, and `accountOfExternalIdentity` to look one up. The verification of a provider's token lives in `dartway_auth_providers_server`.

- **Deleting an account** (D-072, nothing of the person left in the framework's tables — code tickets addressed to their identifiers and the outcomes of their commands go with the account, rather than waiting for the cleanup): `DwDeleteMyAccount` and `DwAccountService.deleteAccount` — `DwAuthConfig.onAccountDeleting` for the project's rows, then the account's files, keys (sessions end) and the account with its identities, in one transaction.

- **`DW_MIGRATE_ONLY=true` makes `DwAppServer.start()` a one-off migration** that serves nothing and ends the process (0, or non-zero with the reason); `DwAppServer.migrate()` does the same without ending it. `dartway deploy` migrates this way between stopping the old server and starting the new one (D-070).

- **`DwCallHandler.command(recordsSuccess: false)`** skips storing a successful outcome under the idempotency key, for a command whose own unique keys make a repeat harmless and which is sent often (analytics batches); refusals are still recorded.

- **A job runner claims only the jobs its process declares.** During a deployment the old server claimed a recurring job the new one had just added — due at once — and threw on the unknown name, stopping every job of that process while the row stayed due; a queued job of a kind only the new code enqueues was marked failed for good. Both now wait for a process that declares them; queued jobs nobody here declares are logged at start.

- **A finished upload with no object is logged** (#224): the refusal `DwUploadRefusal.missing` now leaves a warning with the file id, expected size and type, bucket and key — the only server-side trace when an upload that reported success left nothing in the bucket.

- **Alerts have a ceiling across signatures** (#257): `DwServerSettings.alertsPerMinute` (10). Past it an incident is only logged, and the next alert carries how many were held back — many different failures at once no longer exhaust Telegram's 20-a-minute limit and lose alerts to its refusals.

- **Jobs know their run and announce as they go.** `ctx.job` (`DwJobAttempt`: `attempt`, `maxAttempts`, `isLastAttempt`) in a job's handler, `null` elsewhere. A non-transactional job's publications inside a `ctx.transaction` are delivered when that transaction commits, rather than when the job ends.

- **`ctx.publish(channel, item, exceptAccounts: {...})`** keeps one publication from those accounts: their live connections do not receive it, nor does a command's response when the caller is one of them. An object published twice in a call travels as its last publication, exceptions included (D-066).

- **`DwAppServer.runInContext(work)`** (and `DwTestServer.runInContext`): server-level work with a
  real `DwCallContext` — background, no caller, one transaction, effects delivered after commit and
  none on a throw. A domain service that needs a context could only be reached through a command or
  a job written for the purpose (D-065).

- **The server reads and writes its own files**: `ctx.files.read(fileId)` answers the bytes of a
  confirmed file, public or private; `ctx.files.readLink(fileId)` a short link another service can
  fetch; `ctx.files.store(purpose, accountId:, bytes:, contentType:, fileName:)` a new confirmed
  file the server made, by the purpose's rule. None asks `canRead` or `canUpload`. A stored file
  is confirmed in the caller's transaction; rolled back, it is removed with its object as an
  unfinished upload (D-062).

- **Failed jobs are no longer kept forever.** `dw.cleanup` removes a job that ran out of attempts
  once `DwServerSettings.failedJobRetention` (30 days by default) has passed since it failed.
  Such rows stay for the operator to read and re-enqueue, but nothing did either on its own, so a
  job failing on every run of a schedule added a row an hour for as long as the server lived.

- **`DwAppServer(migrationsDirectory:)`**: a server run from its sources refuses to start on a
  pending migration edited after its checksum was sealed, and says to `rehash`. The template and
  the example pass `lib/src/migrations`; a compiled server has no such directory and checks
  nothing.

- **Server modules.** `DwAppServer(modules: [...])` takes `DwServerModule`s —
  framework satellites such as push — each bringing migrations under its own
  namespace (applied after `dw`, before `app`), handlers for calls the project
  may not answer itself, jobs named `dw.<namespace>.…`, startup problems of
  its own, and `close()` on stop. `ctx.module<M>()` reaches a module's runtime
  from a handler, which is how `ctx.push` exists without a global.

- **Accounts, keys and identities without SQL (D-042 – D-050).** A project
  never queries `dw_account`, `dw_identity` or `dw_auth_key`; `ctx.accounts`
  (`DwAccountService`) covers them:
  - **session keys**: `issueKey(accountId, label:, kind: personal)` →
    `({DwSessionKeyInfo key, String token})` — the token exists only in that
    answer (stored as SHA-256; a command whose handler minted one stores no
    successful outcome, so a retry runs again); `listKeys(accountId)`;
    `revokeKey(keyId, {accountId})` → `bool`, at once in this process — the
    token cache forgets the key and live connections on it lose their
    subscriptions with `rejected`, as after a sign-out; other processes within
    `tokenCacheTtl`. Sign-in keys are `DwSessionKeyKind.app`, labelled
    `Dw-App-Version · User-Agent` (sanitised, 200 characters).
  - **`ctx.sessionKey`** (`DwSessionKeyInfo?`): the key that authenticated
    the call — its id, kind and label — on calls, channel subscription checks
    and routes. **`DwHttpRoute.get/post/any(..., auth: DwRouteAuth.optional |
    required)`** reads `Authorization: Bearer` (401 for an unknown, revoked or
    required-but-missing token; 400 for a malformed header); the default
    `none` reads nothing, as before.
  - **identities**: `listIdentities`, `listIdentitiesOf` (batch),
    `accountsMatching(fragment, {kinds})`, `moveIdentities(from, to,
    {kinds})` and `removeIdentities(accountId, {kinds})` — transactional,
    under the per-identifier locks sign-in takes, revoking nothing.
  - **built-in `DwRequestIdentifierCode` / `DwConfirmIdentifier`**: a
    signed-in caller attaches an identifier, or changes theirs (`replace`), by
    one-time code without signing in again — sign-in's normalization, limits
    (shared per identifier), `fixedCode` and `deliverCode` (`ctx.accountId` is
    the caller). Tickets are bound to their purpose and account. Another
    account's identifier is refused `dw.identifierTaken` only after the right
    code.
  - **`DwAuthConfig.onIdentifierChanged(ctx, DwIdentifierChange)`**, in the
    same transaction, for every change to an existing account's identifiers
    (confirm, move, remove); a throw rolls the change back.
- **Breaking: `onAccountCreated`'s last argument is `DwAccountOrigin`** —
  `DwSignInOrigin(registration)` or `DwToolOrigin()` from
  `DwAccountService.ensure` — instead of a registration map that was empty for
  a tool. `ensure`'s identities are unverified (`verifiedAt == null`) until
  they sign in.
- **Framework migration `20260914_220000_dw_keys_and_identities`**:
  `dw_auth_key.kind`, `label`; `dw_identity.verified_at`;
  `dw_code_ticket.purpose`, `account_id`.

- **Publications keep their channel through delivery (D-036).** The response
  transport groups what a command published by channel, filtered by the named
  live connection's subscriptions by exact channel.
- **`DwChannelRule.ofCaller(kind)` (D-037):** a connection subscribes to its
  own account's key only; handlers publish with
  `DwLiveChannel.forAccount(kind, accountId)`. `ctx.publish` / `ctx.revoke` of
  an unresolved `DwLiveChannel.ofCaller` throw `ArgumentError`.
- **Live-socket origin check compares full origins** — scheme, host and port.
  The origin the upgrade was sent to (its `Host`) is allowed;
  `DwServerSettings.allowedOrigins` entries are full origins
  (`https://app.example.com`, `http://localhost:5000`), and the server refuses
  to start with one that is not. Previously any port or scheme of an allowed
  host passed.
- **Standard reason phrases** on every status line: `dart:io` wrote
  `Status 422` / `Status 426` / `Status 429`; now `Unprocessable Content`,
  `Upgrade Required`, `Too Many Requests` (RFC 9110/6585, `413` is
  `Content Too Large`). `DwTestAnswer.reasonPhrase`.
- **File uploads (D-034): the bytes never pass through the app server.**
  `DwAppServer(files: DwFileStorage(DwFileStorageConfig(...), rules: [...]))`
  on any S3-compatible storage; `DwFileStorageConfig.fromEnvironment` reads
  `DW_STORAGE_*`. A `DwUploadRule` per purpose states visibility (no
  default), `maxBytes`, exact content types and `canUpload`; a purpose without
  a rule refuses. The server names every object
  (`<purpose>/<account>/<192 random bits>.<ext of the type>`), presigns a PUT
  bound to the declared length, type and `if-none-match: *` (no overwrite, not
  even through the same ticket), confirms by `HEAD` under the row's lock
  (missing → `dw.uploadMissing`, a refusal; another size or type →
  `dw.uploadMismatch`), and answers private files through short presigned
  GETs behind `DwFileStorage.canRead` (default: the uploader). Unfinished
  uploads count against `maxPendingUploads` per account and are removed with
  their objects by the framework job `dw.files.cleanup` once ticket and grace
  have passed.
- **Two buckets: public and private, each as a whole.**
  `DwFileStorageConfig(publicBucket:, publicBaseUrl:, privateBucket:)`
  (`DW_STORAGE_PUBLIC_BUCKET`, `DW_STORAGE_PUBLIC_BASE_URL`,
  `DW_STORAGE_PRIVATE_BUCKET`; `bucket` / `DW_STORAGE_BUCKET` are gone). A
  rule's visibility picks the bucket: public objects are read anonymously
  through `publicBaseUrl`, private ones only through presigned links after
  `canRead`. A public bucket needs `publicBaseUrl`; the two must differ; a
  public rule without a public bucket, or a private rule without a private
  one, fails startup. `dw_stored_file.bucket` records where each object is,
  so cleanup, `ctx.files.delete`, finishing and links address that bucket,
  and a public URL is given only for files in the configured public bucket.
- **The server checks its buckets at startup** (`verifyBuckets`, default on;
  `DW_STORAGE_VERIFY_BUCKETS=false` turns it off where storage is unreachable
  while the server starts). For each configured bucket: a signed `HEAD`, a
  probe object `_dartway/visibility-probe` written with the keys, then
  without credentials: the public probe must read back through
  `publicBaseUrl`, the private one must be refused, and neither bucket may be
  listed. Anything else refuses startup with one problem per finding.
- **`DwFileStorageSetup.provision(config)`** creates both buckets on a storage
  the project runs (MinIO in development, tests, deploy), sets the public
  bucket's policy to anonymous `s3:GetObject` only
  (`DwFileStorageSetup.publicReadPolicy`) and deletes the private bucket's
  policy. Idempotent.
- **`DwTestStorage`** (`testing.dart`): a provisioned public/private bucket
  pair for one test file on the storage of `DW_STORAGE_*`, with `config`,
  `keys(bucket)` and `drop()` — the storage counterpart of `DwTestDatabase`.
- **`ctx.files`** (`DwFileService`): `requireOwned(fileId, purpose, field:)`
  for rows that reference a file, `publicUrls(ids)` in one query (no ids
  answer empty without a query, even on a server without storage), `delete`
  (the row in the caller's transaction, the object by the retried job
  `dw.files.deleteObject` after commit). `DwCallContext` gains the getter.
- **AWS Signature Version 4 in the framework**, no S3 SDK; pinned by the AWS
  SigV4 test suite and the S3 API reference examples.
- Framework migrations `20260914_000000_dw_stored_file` and
  `20260914_180000_dw_stored_file_bucket` (`dw_stored_file`, unique by bucket
  and key;
  `account_id` without cascade, so an account's files are deleted first and no
  object is orphaned). Without `files`, the file calls answer as incidents and
  `ctx.files` throws. `DwTestServer.connectClient` takes `storageTransport`.
- **`20260914_180000_dw_stored_file_bucket` migrates a table that holds files
  (D-056).** Its first text added `bucket` `NOT NULL` outright and failed on
  any database with a stored file. The column is now added nullable, and rows
  without a bucket stop the migration with the two statements that record the
  bucket their objects are in — the single `DW_STORAGE_BUCKET` of that time,
  which no migration can know; once recorded, the column becomes `NOT NULL`.
  Databases that applied the first text keep their ledger row: the migration
  declares that text's checksum in `supersededChecksums`.

<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [5.0.0] - 2026-12-03

### Changed

- **Breaking:** Scalar decimal properties, including typed edge properties,
  use canonical ordered keys. Equal values share one key for comparisons
  and uniqueness. Round trips drop display scale and the sign of zero.
  Decimal filters, sorts, keysets, distinct, and min/max/first now use numeric
  order. Existing scalar decimal properties require a backfill.
  [Migrate scalar decimals](documentation/how-to/upgrading.md#migrate-scalar-decimals).
- Backfill checks for scalar decimal collisions across covered unique indexes
  before writing, including when an index spans several tenant scopes.
- **Breaking:** The optional CDC sink requires Replicant 4.x. Update the host's
  direct `replicant` dependency and review its start options.
  [Upgrade CDC hosts](documentation/how-to/upgrading.md#cdc-hosts).

### Security

- The `ash` requirement rises to `>= 3.39.0 and < 4.0.0-0`, so no host resolves an ash affected
  by GHSA-82c8-2w33-xggc (`forbid_if` and `authorize_unless` runtime checks), GHSA-85xv-49qm-66hh
  (runtime checks deciding on attributes they were not given) or GHSA-hg4m-9gg5-r5hj (atomic bulk
  update and destroy skipping related read policies). The lock moves to ash 3.39.0.

## [4.1.0] - 2026-12-02

### Added

- Support Arcadic 4.0.1 and later alongside Arcadic 3.1 and exercise generated uniqueness
  constraints over HTTP and gRPC.

### Fixed

- Surface Arcadic's taken-name and ambiguous conflict verdicts as redacted backend
  failures. Confirmed duplicates still report a uniqueness error, including at commit.
- Report an unconfirmed transaction commit as a redacted backend failure with
  `outcome_unknown`. Do not replay writes whose effects are unconfirmed or partial.
- Return generic gRPC server rejections without retrying the write.

## [4.0.0] - 2026-12-02

### Changed

- **Breaking:** Generated primary-key indexes enforce uniqueness across tenants for
  attribute-tenanted resources. A create or upsert that reuses another tenant's primary
  key fails with a uniqueness violation. Run `mix ash.codegen enforce_primary_keys` and
  `mix ash.migrate` to replace the existing index. Resolve any duplicate keys on the
  reported type before retrying the migration.
  [Upgrade primary-key indexes](documentation/how-to/generate-migrations.md#upgrade-primary-key-indexes-for-attribute-tenancy).
- **Breaking:** Codegen refuses identities with `nils_distinct?: true` when their generated
  index is composite and includes a nullable field. This includes an identity key paired
  with a tenant discriminator. To keep the field nullable, add the identity to
  `skip_unique_indexes`, then generate and apply a migration to drop the old index.
  [Upgrade identity indexes](documentation/how-to/upgrading.md#identity-indexes).

### Fixed

- Initialize primary keys and insert properties when ArcadeDB first saves a vertex during
  an upsert or bulk create, so writes work with generated indexes.

## [3.3.0] - 2026-12-02

### Added

- Manage context tenant databases as a fleet, with collision checks before schema changes.
- Provision tenants and apply migrations from an Elixir release.
- Adopt existing databases with verified baselines and check for schema drift on demand.
- Install a client scaffold and Ash setup aliases with Igniter.

### Changed

- Require `arcadic` 3.1 or later in the 3.x series for public migration history, rollback
  preflight, and guarded database drop.

## [3.2.0] - 2026-12-02

### Added

- Generate deterministic ArcadeDB migrations and chained schema snapshots from Ash resources.
- Apply and reverse shared-database migrations through Ash's generic Mix tasks.

### Changed

- Require `arcadic` 3.0 or later in the 3.x series for schema migrations.

## [3.1.0] - 2026-12-02

### Added

- Support Ash `like/2` and `ilike/2` filters and pushed expressions with bound SQL-style patterns.

### Changed

- Accept `arcadic` 3.x alongside 2.1 and later.

### Fixed

- Apply atomic expressions in single-record updates to the stored row and return the saved values.
- Reject writes to the tenant discriminator during single-record updates.

## [3.0.0] - 2026-12-01

### Changed

- Supply the caller's context and read-action arguments to traversal preparations before they run.
- Normalize graph tenants for each endpoint and reject traversals with incompatible stored
  discriminators.
- **Breaking:** Reject a blank context tenant before invoking `tenant_database` and return
  Ash's typed tenant-required error before rendering a read or query-scoped write.
- Build each CDC sink's resolver index at runtime and cache it by sink module so sinks
  sharing a slot name cannot reuse each other's index.
- **Breaking:** Use Ash attribute sources as physical ArcadeDB property names. Migrate renamed
  properties and indexes before upgrading.
- Use the changeset timeout for query-scoped updates and deletes.
- **Breaking:** Reject duplicate edge names and use Spark's uniqueness checks for declarations
  of each search index kind.
- **Breaking:** Apply the runtime identifier rules to resource and edge labels at their
  DSL declarations.
- **Breaking:** Validate search, graph, backfill, and CDC options with Spark. Reject undeclared
  edge and action argument references when compiling a resource. Verifier errors point to
  their DSL declarations when Spark source annotations are available.
- **Breaking:** Report ArcadeDB transport and stored-data failures as redacted
  `Ash.Error.Unknown` errors.
- Let the HTTP transport encode ordinary read parameters once while retaining pre-session
  validation for lock reads.
- Adopt Ash's `mix check` tooling and REUSE licensing.

### Documentation

- Organize the AshArcadic guides and Livebook by task and add a compatibility table.

## [2.1.0] - 2026-11-29

### Changed

- The optional CDC sink accepts Replicant 2 as well as 1.6 (`>= 1.6.0 and < 3.0.0-0`); the
  lock moves to Replicant 2.0.0. The Replicant sink API the sink uses is unchanged between
  them. Replicant 2 supports PostgreSQL 15 through 19 and removes the wal2json decoder; see
  the [CDC upgrade instructions](documentation/how-to/upgrading.md#update-dependencies) before a host moves.

## [2.0.0] - 2026-11-29

### Changed

- Qualify Hex archives in CI and publish them through the shared Hex action with workload identity.
- Require Arcadic 2.1 for candidate-scoped and composite full-text search.

### Added

- Backfill selected resource properties with `AshArcadic.StoredValueBackfill.run/3`.
  It supports tenant-scoped batches, dry-run counts, and retries against the same snapshot.

- Support `Ash.Query.lock(:for_update)` for HTTP record reads in a repeatable-read
  session, with a typed transaction conflict for retrying read-merge-write.

- Route resource connections from Ash tenant and action context, and bind
  transaction sessions to their connection route and opening host.

- Declare keyed native edges for idempotent parallel relationships, deletion by key,
  and transactional relocation between endpoints.

- Declare `full_text_index` over one or more string attributes and search it with
  `VectorSearch` `kind: :fulltext`. Results carry BM25 scores and honor the same tenant and
  caller filters as vector searches.

### Breaking

- Hybrid `{:fulltext, index_name}` arms now reference a declared `full_text_index`. For an
  existing single-property index, add `full_text_index :document_text, properties: [:body]`
  and use `{:fulltext, :document_text}` in the arm.
- Native Ash storage is now used for writes and filters. Backfill non-nil `:term`
  properties and their NewType or array equivalents written by 1.5.0. Older
  values lack the native Erlang term representation. Use `AshArcadic.StoredValueBackfill.run/3`.
- Backfill 1.5.0 properties of type `{:array, :binary}` or
  `{:array, :url_encoded_binary}`, including nested arrays and NewType equivalents.
  Older array elements were written as raw text, while the new format decodes
  them as base64. Typed map fields, `:struct`, `:keyword`, `:tuple`, `:union`,
  and custom types need a backfill where the previous stored form differs from
  their declared native or embedded representation. Boolean values stored as `:atom`
  likewise move from JSON booleans to strings. See the [stored value upgrade
  instructions](documentation/how-to/upgrading.md#stored-attribute-values) for the exact formats
  and when the backfill needs the original typed value.

### Fixed

- Preserve stored properties named `score` or `distance` in vector results, and
  keep traversal and inline aggregate reads on the source connection route.
- Limit keyed edge deletion to one matching placement and reject relocation
  requests with a missing destination.
- Advertise `:for_update` for clients declaring the HTTP transport.

- Load stored graph properties through their declared Ash types, including atoms, enums,
  and custom stored casts. Decode failures omit property values and type error details.

## [1.5.0] - 2026-11-24

### Changed

- **`db_connection` gets a floor of 2.10.3**, declared as an optional dependency so it binds
  only where replicant's Postgrex brings it in. 2.10.3 closes EEF-CVE-2026-133555 /
  GHSA-gmmq-fw75-wq46 (code execution via the `:log` option of forged `DBConnection.Stream`
  structs, db_connection 1.1.0 to before 2.10.3). The lock moves to db_connection 2.10.3.
- The notebook runner reads dependency requirements from `mix.exs` source instead of loading
  the project, so `Mix.install` defines the project module once.
- **The `ash` floor rises to 3.38.1** (was `~> 3.11`), so no host resolves an ash affected by
  GHSA-m5v6-3qwf-6w9r (code execution and SQL injection through a forged keyset pagination
  cursor, ash 3.31.3 to before 3.38.0) or GHSA-rwmx-99mc-qr2x (`Ash.Type.Keyword` skipping its
  field types' input validation, ash 3.24.0 to before 3.38.1). The lock moves to ash 3.38.1.
- Install snippets describe the advertised release and CI checks their requirements against
  Hex (or `mix.exs` before publication). Notebook checks use the checkout's dependency
  requirements while the published notebooks keep the released set; no library behavior changes.
- Docs build with ex_doc 0.40.5 (a dev-only tool; nothing a consumer resolves changes).
- rewrite 1.3.1 (via igniter, dev and test only), which compiles without the Elixir 1.20
  xref deprecation warning; nothing a consumer resolves changes.
- CI's shared toolchain reader moves to the version that also probes Java and other
  runtimes; the Elixir and Erlang checks are unchanged.
- **The optional `replicant` floor rises to `~> 1.6`** (was `~> 1.5.1`), still
  `optional: true`. replicant 1.6.0 requires Postgrex `~> 0.23`, which clears password and
  SSL options from the connection process after connect and fixes async messages during
  replication startup; no replicant API that ash_arcadic uses changed. A CDC host moves its
  own `{:replicant, ...}` to `~> 1.6`. The lock moves to replicant 1.6.0 and postgrex 0.23.0.

## [1.4.0] - 2026-11-20

### Changed

- arcadic moves to `~> 2.0` (2.0.0). arcadic 2's breaking changes are all in its optional
  Bolt transport, which ash_arcadic does not use; the HTTP data layer is unchanged. A host
  that also depends on arcadic directly needs `~> 2.0` there too.
- Every lane tests the dependency tree a host on its Elixir can run:
  `scripts/ci_host_mode.exs` reads every locked dependency's own Elixir requirement, leaves
  out an optional dependency whose chain needs a newer Elixir, and fails the lane if a
  required one does. The floor lane therefore tests a non-CDC host (`replicant` needs
  1.20.3): the replicant-free build is force-compiled with warnings as errors and runs the
  unit and live integration tests, excluding CDC tests. Compatible lanes continue to run the
  CDC tests. The default-toolchain replicant-free compile-only job becomes
  `without-optional`: `ci_host_mode.exs --without-optional` removes every optional
  dependency, and the smallest host is force-compiled with warnings as errors and
  unit-tested on the default Elixir, whatever the lanes' Elixir versions.
- The publish job's timeout is measured: 5 minutes, from its first green run (103 s with no
  cache, run 44719239494, the 1.3.0 publication). It was 90 minutes while unmeasured.

## [1.3.0] - 2026-11-20

### Security

- **The optional `replicant` floor rises to `~> 1.5.1`** (was `~> 1.2`). replicant 1.5.0
  makes snapshot reads respect publication column lists and row filters. Below it, an
  initial or incremental snapshot read columns outside the publication's column list and
  rows outside its row filter, and the CDC sink mirrored them into ArcadeDB. The floor is
  1.5.1 because 1.5.0 removed `Replicant.QueryBuilder.table_columns/0`. Only hosts that use
  the CDC sink resolve `replicant`; see the upgrading guide.

### Changed

- CI's live suite and the tour run against ArcadeDB **26.11.1**, digest-pinned: the current
  release, and the image arcadic pins. It was 26.8.1. The daily canary still runs against
  `latest`.
- The lock moves to ash 3.37.7, spark 2.7.10, reactor 1.0.8, replicant 1.5.1, finch 0.25.0,
  nimble_options 1.2.0, nimble_pool 1.2.0 and telemetry 1.4.3, so CI tests what a fresh
  consumer resolves.

- Qualification builds the package archive twice with Hex 2.7.0 and requires identical
  bytes, builds the docs archive once with a `release.json` naming the package, version and
  commit, and inspects both. Publication builds without a
  cache or key, uploads only what Hex does not yet serve from a directory without a Mix
  project, and reads both back. A second dispatch on the same commit finishes the first:
  the served package must equal the build, and served docs are kept, never compared. It
  refuses first publications, retired versions, missing changelog sections, package byte
  mismatches and served docs whose `release.json` names another release or a commit off the
  default branch's history. The package, the inspected served docs, checksums and release
  notes read from the published commit's CHANGELOG leave as `release-assets` for infra to
  attach to the GitHub release. Every job's
  timeout is about twice its slowest green run without a cache, and its comment names that
  run; publication keeps a 90-minute timeout until its first green run.
- CI verifies exact runtime versions from `.tool-versions`, checks package contents and
  metadata before publication, and uses measured job timeouts. Publication refuses a
  non-default branch or an already tagged version; matching partial publications can resume.
- CI runs every test command with `--warnings-as-errors`, so a warning in a test file
  fails the build.
- CI actions run on the Node.js 24 runtime: `actions/checkout` v7, `actions/cache` v6
  and `erlef/setup-beam` v1.
- CI and the canary restore their caches and never write them. The
  `cache-warmer.yml` run on each default-branch push, daily and on demand is the one writer.
  Every landing run starts from compiled `deps` and `_build` and a built dialyzer PLT.
- Add the dev/test dependency `mix_audit ~> 2.1` and run both Hex and dependency
  security audits, with the unused-lock check, through `mix audit` in qualification.

### Fixed

- `usage-rules.md` told CDC hosts to add `{:replicant, "~> 0.3"}`, stale since 1.0.0; it now
  names the current floor, as the README, the sink docs and the tour do.

## [1.2.3] - 2026-11-17

### Fixed

- arcadic 1.2.3 → **1.2.4**, and the floor rises to `~> 1.2.4`. The ArcadeDB 26.12 line
  rejects the three-argument `SEARCH_INDEX(ref, q, {metadata:true})` that arcadic emitted
  for scored full-text search, so a hybrid vector search with a full-text arm failed on
  26.12. This was the 2026-11-17 `arcadedb:latest` canary failure (three
  `VectorSearchSparseHybridTest` cases). arcadic 1.2.4 emits the two-argument form, with
  identical rows, order and scores on the older lines.

### Security

- The lock moves ecto to 3.14.3, which closes EEF-CVE-2026-118391 (HIGH: unbounded query
  cache growth from interpolated JSON paths and splice lists). ecto reaches this library
  through Ash; a host application resolves its own ecto, so update it there too.
- arcadic 1.2.4 requires grpc `~> 1.1` for its optional gRPC transport, which closes
  EEF-CVE-2026-121808 (Erlpack codec memory exhaustion) for applications that enable it.

### Documentation

- The tour runs again on current Ash: its `Mix.install` sets
  `config :ash, default_string_length_count: :codepoints`, which Ash now requires
  (without it every resource definition raises `Spark.Error.DslError`). The README's
  install steps show the same line.
- Ship the Livebooks in the Hex package and ExDoc, and run every shipped notebook against
  a live ArcadeDB on each qualification run and the latest-image canary.

## [1.2.2] - 2026-11-01

### Fixed

- arcadic 1.2.2 → **1.2.3**: the 26.11 server line (26.11.1-SNAPSHOT) renamed the
  missing-database exception to `DatabaseNotFoundException`, so a never-created
  database read surfaced `:server_error` instead of `:database_not_found` — this
  was the 2026-11-01 `arcadedb:latest` canary failure. arcadic now maps all three
  server-line shapes to `:database_not_found` and carries a live drift-guard test;
  verified here against 26.11.1-SNAPSHOT (`ConnectionFailureRedactionTest` 5/5, the
  exact canary-red test).

## [1.2.1] - 2026-11-01

### Security

- Dependency lock refreshed: ash 3.37.2 closes **CVE-2026-96581 (HIGH)** — an upsert
  on the primary key in Ash ignores attribute multitenancy, so one tenant can read,
  overwrite and take over another tenant's records — and CVE-2026-114214 (MEDIUM) —
  loading a through relationship with a limit of 1 ignores the through path and
  returns unrelated destination records. Neither is in this layer's own code (its
  writes scope tenancy per endpoint, tripwire-tested), but both apply to every host
  app until the bump. arcadic 1.2.1 → 1.2.2 rides along (its library-wide value-free
  conn-guard is transparent here — verified by the full live suite); with splode,
  igniter, sourceror and crux transitive updates. `mix hex.audit` is clean.

### Fixed

- The read-encode-gate poison tripwire no longer false-fires on digits inside
  stacktrace frames embedded in Splode error messages: ash 3.37.2 places
  `Ash.aggregate/3` at `ash.ex:1255`, and the bare `"255"` sentinel check matched
  the line number, not the poison. Value-freedom is now asserted on the message
  with stack frames stripped — the leak payloads (a Jason raise, an inspect) are
  never frame lines — and the assert stays red-capable for a payload leak.

## [1.2.0] - 2026-10-16

### Fixed

- **Tenant isolation on destination-only multitenant edges (BLOCKING review catch).** An
  edge whose SOURCE resource is not `:attribute`-multitenant but whose DESTINATION is
  emitted NO tenant clause at all — the MATCH bound any tenant's vertex by bare
  destination PK (create AND destroy), a cross-tenant write hole. Edge writes now scope
  tenancy PER ENDPOINT (mirroring the traversal read path): every `:attribute` endpoint
  is scoped by its own discriminator, each value is that resource's
  `parse_attribute(to_tenant)` serialization bound as its own parameter, and a blank
  tenant fails closed before any write. Live tripwire red-proven against the old code.
  Two behavior refinements ride along: edge writes against a custom-`parse_attribute`
  resource now MATCH stored rows (previously the raw tenant never matched, failing
  whole), and an empty `to:` list remains a documented success (no tenant required).
- **Improper-list vector stashes crash value-echoing (cross-vendor catch, executed
  probe).** A crafted vector-search stash (public `set_context` surface) carrying an
  improper list (`[1 | %{secret: …}]` — the `[_ | _]` pattern and `is_list/1` both
  match any cons cell) passed the shape guard and raised `FunctionClauseError`
  inspecting the tail inside arcadic's `Enum` traversal. A `non_empty_proper_list/1`
  guard (`length/1` badarg fails the clause) now rejects improper
  `query_vector`/`query_tokens`/`query_weights`/`arms`/arm lists value-free, and a
  stash that is neither a map nor nil fails closed instead of silently degrading to an
  ordinary (unranked, un-`k`-bounded) read.
- **ArcadeDB 26.10 server drift — temporal comparisons.** 26.10 stopped coercing stored
  ISO8601 strings to native temporals, silently inverting the 1.1 fix (the wrapped
  param matched nothing; the bare string did). Comparisons now wrap BOTH sides —
  `datetime(n.at) > datetime($p)` (and `localtime()` for `:time`) — correct on every
  supported server version (probe-verified against 26.8.1 and 26.10.2, gt/eq/lt).
- **ArcadeDB 26.10 server drift — `:map` attributes.** 26.10 enforces the openCypher
  property-value rule (a map-valued property write is rejected 400
  `InvalidPropertyTypeException`; upstream #7639). `:map` (and `{:array, :map}`)
  values now ride the wire as a canonical JSON string — recursively sorted keys (equal
  maps encode identically, so equality/`in` filters are order-insensitive), soft-fail
  to the original value on unencodable content so the pre-wire encode gates stay the
  Rule-4 defense, and a symmetric lenient decode that still reads legacy
  embedded-document rows. The ≤26.9 32-level nesting cap is gone (60-level maps
  round-trip). Known upgrade fine print: `:map` equality/`in` filters match
  new-format rows only (see [Migrate embedded maps](documentation/how-to/upgrading.md#migrate-embedded-maps)).
- **Missing database across server lines.** arcadic 1.2.1 (a new dependency floor of
  `~> 1.2`) maps 26.10's 404 `DatabaseNotAvailableException` to the same
  `:database_not_found` reason ≤26.9 answered with 500
  `DatabaseOperationException`.

### Changed

- **Dependency floors:** `arcadic ~> 1.2` (typed value-free `:invalid_params` encode
  errors at the wire — arcadic 1.1 raised `Jason.EncodeError` echoing the bytes;
  ash_arcadic's pre-wire encode gates still fire first and name the offending
  attribute), `ash ~> 3.36` (closes EEF-CVE-2026-94201 HIGH and EEF-CVE-2026-101028;
  `mint 1.11.0` rides arcadic's floor — `mix hex.audit` clean).
- **Encode-gate symmetry:** single-row `update`/`destroy` now encode-gate the COMPLETE
  params map (PK match values + changeset-filter literals) like their five sibling
  write constructors — a poisoned filter literal fails closed value-free naming the
  param instead of surfacing as the wire-level generic encode error.
- **`vector_search` redaction narrowed to its live sources:** `safe_vector_call`
  rescues only `ArgumentError` (arcadic's value-free client-side validators); the
  arcadic-1.1-era `Jason.EncodeError`/`Protocol.UndefinedError` arms were dead on
  arcadic ≥ 1.2 (the transport answers the typed `:invalid_params` error, which
  redacts through the standard atom renderer) and keeping them masked genuine logic
  bugs.

### Added

- **Replicant compile verifier:** a `replicant` mirror resource whose data layer is not
  `AshArcadic.DataLayer` now fails at compile (the sink mirrors through AshArcadic's
  own write machinery) instead of failing scrubbed at sink runtime.
- **Snapshot watermark monotonicity:** the CDC sink's snapshot handoff write is
  monotonic by construction (a repeated or older snapshot LSN never regresses the
  durable checkpoint; a corrupt stored watermark self-heals) and the acknowledgment
  returns the effective durable watermark.
- **Unmapped-column observability:** the sink logs a value-free warning (once per
  `{resource, column}` per BEAM) when an arriving source column maps to nothing —
  schema drift that previously advanced the checkpoint silently.
- **`write_conflict_retries` config validation:** a non-positive-integer value falls
  back to the default instead of unbounded-looping (every integer sorts below atoms).
- **`update_many` per-call timeout parity:** the changeset's `timeout` reaches the wire
  on `update_many` like every other write path.

## [1.1.0] - 2026-08-23

### Added

- **Whole-response bounding (arcadic 1.1.0).** A timeout applied by this data
  layer (any of the three layers: Ash-resolved per-call, the resource default,
  or the client conn) now sets BOTH wire bounds — `timeout` (max wait per
  received chunk) and `request_timeout` (the whole-response cap, new in
  arcadic 1.1.0 → Finch) — so the knob means what it reads: the call does not
  exceed it, even against a peer that trickles bytes (a per-chunk bound alone
  cannot stop a slow drip; the previous fine-print caveat is RETIRED).
  Requires `arcadic ~> 1.1`.
- **401 credential-failure coverage (live).** "A true 401 is unreachable
  through this stack" was an unverified claim — live-probed on the pinned
  26.8.1, a garbage bearer token gets HTTP 401 (body: only
  `error`/`requestId`, no exception FQN). arcadic 1.1.0 maps the 401 class to
  `:unauthorized` (previously fell to the generic `:server_error`), and the
  integration redaction suite now drives the class through a read:
  `ArcadeDB error (unauthorized)`, value-free (no server text, no token).
- **Test-suite URL normalization.** `ARCADIC_TEST_URL` is userinfo-stripped in
  test support (`test/support/test_url.ex`): credentials ride
  `ARCADIC_TEST_PASSWORD` + the auth tuple. A userinfo URL previously
  defeated credential-override fixtures silently (URL creds win at the HTTP
  layer) and now raises at `Arcadic.connect/3` (arcadic 1.1.0 conflict
  guard); the suite is green under BOTH env shapes.
- The [performance guide](documentation/how-to/performance.md) consolidates
  tuning guidance. Every
  server behavior was checked on the pinned 26.8.1 before publication: buckets (a type without a `BUCKETS` clause gets a single bucket
  — probed via insert @rid clusters; the hard cap is 32, `BUCKETS 64` rejected
  "maximum is 32"; no ALTER-based widening on 26.8.1; 12-way concurrent
  `bulk_create` runs 100% on both a default and a `BUCKETS 32` type through
  the data layer's retry stack), property indexes (declare `CREATE PROPERTY`
  first — a `FULL_TEXT` index over an implicitly auto-created property fails
  `SchemaException`, re-probed; SQL index types are `UNIQUE | NOTUNIQUE |
  FULL_TEXT`, `EXPLAIN`-verified index use), and the `max_vector_candidates`
  ceiling (default 10 000, fail-closed never-truncate, validated
  pos_integer config, telemetry event, `:context` as the scale answer).
  The `max_vector_candidates` knob previously had NO test anywhere — added
  `test/data_layer/vector_candidate_ceiling_test.exs` (ceiling trip + within-
  ceiling pass + the CV-4 config-validation fallback against the fail-open
  string-config hazard), each mutation-red-proven (ceiling-check drop, guard
  drop each red exactly the targeted tests).

- **Timeout surface (R10).** The data layer now declares Ash's `:timeout`
  capability and adds a per-resource receive-timeout default, both applied
  through one mechanism (per-op conn derivation) so every wire path — reads,
  writes, aggregates, vector search, traversal, session ops — inherits it:
  - `Ash.Query.timeout/2` and call-site read `timeout:` opts are accepted
    (previously a `TimeoutNotSupported` error). They bound the whole action's
    wall clock via Ash's task wrapper (outside transactions), the ash_postgres
    split: a read action's own `timeout` option (and the
    `context data_layer: %{timeout: …}` convention) additionally bounds each
    wire call, as does `changeset.timeout` on writes.
  - New `arcade do timeout <ms> end` per-resource default — beats the client
    conn's `timeout:` for that resource on every wire call. The only declarative
    knob for slow-write resources (write actions have no `timeout` field in
    Ash, and the domain `execution` default is read-path-only). Fine print
    (security-lens findings, doc-fixed): inside a transaction the session conn
    keeps the FIRST writer's attributes — joining resources' defaults do not
    re-derive it; manual-relationship loads (`Traverse`) ride the
    resource/conn default (Ash's load context never exposes the source
    action's timeout to the data layer).
  - Precedence at the wire: Ash-resolved per-call > resource default > client
    conn; an explicit `:infinity` means "no receive bound for this call". A
    timed-out write is never retried (post-send ambiguity — unchanged).
  - Docs corrected: wire calls were never unbounded-with-no-default — with no
    timeout set anywhere, Req's 15 s per-chunk receive default applies (the old
    "no timeout by default" text in troubleshooting/SECURITY overstated it).
    The receive bound is per-chunk, not per-response (documented; a Finch
    `request_timeout` plumbing through `arcadic` would be needed for
    full-response bounds). Timeout tests are mutation-red-proven (capability
    drop, stash drop, derivation drop, changeset-threading drop, precedence
    flip — each red exactly the targeted tests).

- Driven connection-failure redaction tests (unit + live integration). The refused-
  connection, credential-failure (live 403 `ServerSecurityException`), and non-MVCC 5xx
  (live 500 `DatabaseOperationException`, whose `detail` carries the database name)
  classes are now driven through real Ash actions, asserting the error an Ash caller
  receives is value-free: reason class only — no URL, database name, credential,
  attribute value, server `error`/`detail` text, or Cypher. Message and inspect are
  asserted for every class; the log channel is captured where the code paths can log
  (the read error arm and the write begin/unwind path), each log guard proven
  red-capable by a leaky-log-site mutation. Response-body fixtures are live-probed on
  the pinned 26.8.1 image. Documents the two-tier surface: reads surface the
  transport/error reason class; writes inside Ash's transaction wrapper collapse at
  session BEGIN to the static value-free "could not begin ArcadeDB transaction". The
  redaction contract is mutation-red-proven (six scratch mutations — the wrap/begin
  paths plus a leaky read-arm log site — each red exactly the targeted tests).
- Driven large-value edge tests (live integration, boundaries probe-verified on the
  pinned 26.8.1): multi-MB `:string` (4 MB pinned; 16 MB probed) and `:binary`
  (3 MB) attributes round-trip byte-exact through Ash create + read; `:map` nesting
  is capped server-side at 32 parameter levels, of which the write envelope
  (`$props` + attribute key) spends two — so a `:map` attribute holds at most 30
  nesting levels, and deeper writes surface as a value-free `server_error`
  (HTTP 400 nesting guard). Limits documented in `usage-rules.md`; the tests are
  mutation-red-proven (serialize truncation, decode no-op, detail interpolation).
- `AshArcadic.Replicant.Pipeline.start_link/1` + `child_spec/1` unit tests: the
  `:temporary` child semantics (a fail-closed halt stays permanent; the boot
  trigger never auto-restarts into a duplicate pipeline), the fail-closed
  `Impl.config/1` boot (a duplicate `source_table` raises), the
  checkpoint-read-fault halt, the required-opt `fetch!` guards, and the
  `Replicant.start_link/1` error-tuple passthrough (driven with an invalid
  publication — deterministic config rejection, no live Postgres). Mutation-red-proven
  (restart flip, config-call drop, fault-arm resume each red exactly the targeted
  tests).
- `AshArcadic.Client` seam failure-mode tests: a host client whose `conn/0`
  raises, and one returning an invalid conn, both fail the action LOUD as
  `Ash.Error.Unknown` (Ash's callback-exception wrapper, original nested and
  attributed) — never swallowed, never fallen back to a default connection.
  The invalid conn dies at `resolve_conn/2`'s struct guard before any wire
  call. Mutation-red-proven (a swallow-and-fallback rescue in `conn_for` and a
  dropped `%Conn{}` guard each red exactly the targeted tests).

### Changed

- Documented (no behavior change) why `transaction/4`'s `timeout` parameter is
  not enforced: the transaction marker and ArcadeDB session are owner-process-
  only (process dictionary), so a task-wrapped deadline body would lose the
  session; each wire call is already bounded by the conn's per-call receive
  timeout. Recorded at the callback (`data_layer.ex`) and in the troubleshooting
  guide's timeouts section, with the host-side workaround (wrap the action at
  the caller's boundary).

### Added (community)

- `CODE_OF_CONDUCT.md` (Contributor Covenant 2.1, linked from CONTRIBUTING), a
  bug-report and a feature-request issue template, and a PR checklist template
  that encodes the repo's gates (format/credo/compile×2/test×2/dialyzer,
  red-before-green, CHANGELOG, value-free boundary).
- Deprecation discipline documented (CONTRIBUTING "Versioning & deprecations"):
  the public surface is enumerated, removals require an `@deprecated` minor
  cycle before a major-release removal, and deprecation warnings stay
  actionable and value-free.

### Fixed

- Docs build warnings: text in the [telemetry reference](documentation/topics/operations/telemetry.md) about the
  hidden telemetry module no longer trips ex_doc's hidden-module link check (reworded);
  `SECURITY.md` added to the docs extras so README/CHANGELOG links to it resolve, and
  its own hidden-module reference reworded. `mix docs` now builds warning-free.

## [1.0.0] - 2026-08-22

### Changed

- **Elixir floor moved `~> 1.15` → `~> 1.18`.** The stabilized dep set binds there: ash
  3.32's chain (crux/reactor → `ex_ast ~> 1.18`, `yaml_elixir ~> 1.17`) means a fresh
  dependency resolution will not build below 1.18 — the old floor was untestable and
  false for any new consumer. CDC hosts additionally need `replicant`'s own floor
  (`~> 1.20.3`). CI's floor lane now runs 1.18.3/27.3.
- CI: ArcadeDB service image pinned to `26.8.1` by digest, plus a non-blocking
  `latest` canary job. `latest` is a moving SNAPSHOT (on 2026-08-22 it is
  26.9.1-SNAPSHOT) and the 26.8→26.9 jump changed DDL behavior (FULL_TEXT over an
  implicitly auto-created property) under green CI — an unpinned service made that
  drift silent. The full 785-test suite is verified on 26.8.1 against a live container.

- **Dependency floors moved to the stabilized transports** (verified against the full
  785-test suite incl. live integration, zero code changes): `arcadic` `~> 0.7.1` →
  `~> 1.0`; `replicant` (optional) `~> 0.3` → `~> 1.2`. A CDC host pinning `replicant`
  itself should move to `~> 1.2` in lockstep — see the new upgrade guide.
- Resolved-lock security refresh: all transitive advisories in the dev/test lock (ash,
  mint, hpax, postgrex, ymlr — 10 findings incl. 3 HIGH) cleared by `mix deps.update`
  within existing constraints. CI's `mix hex.audit` now passes clean.

### Fixed

- `mix compile --warnings-as-errors` on Elixir 1.19+/1.20 (unused `require Ash.Query` in
  `AshArcadic.Query.Filter`, and the same warning in 10 integration test files — the
  latter visible only to `mix test --warnings-as-errors`, since test files compile under
  the test task, not `mix compile`).
- Two Elixir 1.20 type-checker findings in Replicant unit tests: a provably-vacuous
  `refute resources == []` (the membership asserts above it fail first on an empty
  list) removed, and a redundant `is_integer(stored)` guard (the value was already
  pinned `=== 10`) dropped from the replay-gate model assertions.
- The `mix deps.audit` alias crashed (`mix_audit` task name was wrong and shadowed by the
  alias itself); it is now `deps.unlock --check-unused` + `hex.audit`, and the redundant
  `mix_audit` dep is dropped (`hex.audit` covers it).

### Added

- **Unit tests for the MVCC autocommit write-retry loop** (`write_command/3` →
  `autocommit_write/4`), fault-injected through the transport seam arcadic documents as
  this repo's mock seam (no server): convergence on both retriable classes
  (`:concurrent_modification`, `:server_error`), bounded exhaustion, deterministic-class
  passthrough (`:timeout`/`:database_not_found`/`:parse_error`/`:unauthorized`/
  `:duplicate_key`/`:not_idempotent` — one attempt each), the `write_conflict_retries`
  knob (bounds attempts; `1` disables), the session-conn bypass (conflicts surface at
  COMMIT), and the two-level design (server `retries: 10` rides every attempt). Every
  property mutation-red-proven.
- **Non-ASCII/escaping round-trip corpus through the live engine** (integration):
  CJK, emoji (incl. ZWJ sequences + skin-tone modifiers), combining marks, RTL scripts,
  straight/curly quotes, backslashes, Cypher-literal and `$param` lookalikes (proving the
  params-only rule on the wire), JSON metacharacters, control bytes, and a long
  mixed-script string — byte-exact (`===`) create→read assertions, plus
  filter-by-unicode on the read path. Documents the Ash-casting boundary: trailing
  whitespace trim and empty→nil are Ash core `:string` defaults applied before the data
  layer (NOT wire loss) — asserted as such.
- CI: current-toolchain lane — Elixir 1.20.3 / OTP 29.0.5 (latest stable pair; dialyzer
  moved here). New-compiler warnings surface on this lane first: Elixir 1.20's
  unused-require and type-checker warnings were invisible on the 1.18 lane. 1.18.3/27.3
  is kept as a compatibility lane; the `compile-without-cdc` guard also moved to
  1.20.3/29.0.5 so the optional-dep contract is checked by the newest compiler.
- **New published guides** (hexdocs extras, linked from README):
  [SECURITY.md](SECURITY.md) (security posture + vulnerability reporting),
  the [troubleshooting guide](documentation/how-to/troubleshooting.md) (the error catalog: every fail-closed error, its
  cause, and its fix — incl. the newly-characterized ArcadeDB behavior that a `FULL_TEXT`
  index cannot be built over an implicitly auto-created property),
  the [telemetry reference](documentation/topics/operations/telemetry.md) (event and metadata catalog),
  and the [upgrade guide](documentation/how-to/upgrading.md) (semantic versioning,
  0.2→1.0 path, the optional-`replicant` recompile dance, config knobs).
- **Livebook tour expanded and re-verified end-to-end** (all 20 cells against live
  ArcadeDB 26.9.x on the 1.0 dep set): new sections for atomic updates, aggregates +
  expression calculations, and sparse + hybrid vector search; hex-first `Mix.install`
  (the badge flow no longer requires a local clone); fixes for the stale
  "seven fail-closed contracts" count (it is eight) and the stale sibling-checkout
  prerequisite.

### Docs

- Stale-claim sweep: README's install snippet now shows the real `ash` floor (`~> 3.11`);
  CONTRIBUTING no longer claims `arcadic` installs as a sibling path dep; `usage-rules`
  keyset-sort set completed (`:ci_string`/`:uuid`/`:date` were already orderable) and the
  `can?(:multitenancy)` shape corrected; tracked-file policy list in AGENTS.md now matches
  reality; CLAUDE.md rewritten as a thin pointer (its bootstrap-era content said no code
  existed).

## [0.2.0] - 2026-07-22

Adds the optional Postgres→ArcadeDB effect-once CDC sink (`AshArcadic.Replicant.*`),
compile-gated on the `replicant` transport so non-CDC hosts build unchanged.

### Added

- **Postgres→ArcadeDB effect-once CDC sink (`AshArcadic.Replicant.*`).** An optional module
  mirroring a Postgres logical-replication stream into an ArcadeDB graph projection exactly once,
  built on the sibling `replicant` CDC transport. A host graph resource declares itself a mirror
  target with the new `AshArcadic.Replicant` extension (`replicant do source_table "orders";
  source_schema "public"; tenant_attribute :org_id; skip [...]; on_truncate :halt|:mirror end`); the
  host wires a sink (`use AshArcadic.ReplicantSink, domains:, checkpoint_resource:, slot_name:` → a
  `Replicant.Sink` impl with `checkpoint/0`, `handle_transaction/1`, `sink_kind :state_mirror`, and
  snapshot bootstrap callbacks), an ArcadeDB-resident integer-LSN watermark
  (`use AshArcadic.ReplicantCheckpoint, domain:, client:`), and a supervised pipeline
  (`AshArcadic.Replicant.Pipeline` — snapshot-on-empty-checkpoint vs resume). **Effect-once** holds
  because the watermark advance rides the SAME `Ash.transaction` (one ArcadeDB session) as the
  mirrored writes: a replayed `commit_lsn` is a no-op via the integer `<=` gate (a nil/never-applied
  checkpoint APPLIES), and a crash mid-apply commits neither the data nor the watermark. The
  library ships the fail-closed contract, not the consumer: a compile verifier rejects `:context`
  multitenancy (which shatters effect-once across databases), rejects a mirror write action with no
  authorizer (the seam-lock precondition), rejects a `sensitive` primary key, and rejects a primary
  key listed in `skip` (a dropped-PK write would forge a fresh identity); the resolver HALTS
  value-free on a non-skipped source column mapped to a `sensitive` target; a sink whose domains
  hold no mirror resource fails closed `:empty_index` (never a silent watermark advance); an upstream
  TRUNCATE is `:halt` (default) or a tenant-blind `:mirror` delete. Value-free CDC telemetry
  (`[:ash_arcadic, :replicant, :transaction, :apply|:skip]`, metadata `slot`/`commit_lsn` only — never
  a row value). `replicant` (on hex) is an `optional: true` dep; a host that uses the CDC sink adds
  `{:replicant, "~> 0.3"}` to its own deps. The three modules with compile-time `Replicant.*`
  dependencies (`AshArcadic.Replicant.Apply`/`Sink.Impl`/`Pipeline`) are compile-gated on
  `Code.ensure_loaded?(Replicant.Sink)`, so a non-CDC host builds ash_arcadic replicant-free. See
  `usage-rules.md` for the full consumer contract.

## [0.1.0] - 2026-07-15

First public release: the Ash Framework `DataLayer` for ArcadeDB, executing native
OpenCypher over the HTTP command API via the `arcadic` transport. Everything below is
the initial surface.

### Added

- **`upsert_condition` support (single-row + bulk).** Previously the condition was silently ignored —
  every conditional upsert clobbered the matched row. Now: condition true → update applies; false →
  skipped (single-row `StaleRecord`, or the existing row flagged `upsert_skipped` under
  `return_skipped_upsert?: true`; bulk omits skipped rows from returned records per Ash semantics);
  no match → plain create. Conditional upserts run a tenant-scoped three-step flow (conditional
  UPDATE → existence probe → CREATE), atomic under the action's transaction; condition literals are
  encode-gated value-free. Cross-tenant isolation mutation-proven.

- **Keyset pagination + `Ash.stream!` (Slice 11).** `can?(:keyset)` advertised (with the required
  `data_layer_keyset_by_default?/0 → false` callback): `page: [after:/before: cursor, limit:, count:]`
  and `Ash.stream!` use efficient cursor pagination over any stored comparable sort attribute
  (`:integer`/`:float`/`:boolean`/`:string`/datetime/time incl. microsecond), with the primary key as
  tiebreaker. Cross-tenant isolated on both strategies; `page: [count: true]` tenant-scoped. A
  `:binary`/`:decimal` sort fails closed `UnsortableField`; a non-stored/calc/aggregate sort fails
  closed value-free `UnsupportedFilter`. Perf guarantee is bounded MEMORY (streaming), not bounded
  time — no sort-index DSL, so add a host-side index for deep-pagination speed.
- **`:async_engine` — concurrent reads/loads (Slice 11).** Probe-verified pool-safe: Ash runs
  independent relationship/aggregate loads concurrently on a read (transactional actions stay sync) —
  always safe/deterministic.
- **Concurrent bulk writes converge (Slice 11).** Every autocommit write statement retries an
  optimistic-lock conflict (`ConcurrentModificationException` — bucket contention) at two levels:
  ArcadeDB's server-side statement retry (arcadic `retries:`) + a client-side jittered-backoff retry —
  both idempotency-safe by construction (autocommit is all-or-nothing) and Ash hooks are never
  re-fired. `Ash.bulk_*` with `transaction: false, max_concurrency: N` converges fully even on a
  default-bucket type (deterministic 80/80 × 10 runs; a batch is one `UNWIND` statement, so
  `transaction: false` costs no atomicity). The default `transaction: :batch` (session per batch)
  conflicts at COMMIT where no statement retry is safe — pre-create hot types with buckets ≥
  concurrency and check `.status` there. Knob: `config :ash_arcadic, :write_conflict_retries, N`.

### Fixed

- **Temporal range/eq/`in` comparisons no longer silently return `[]` (Slice 11).** ArcadeDB
  auto-coerces stored ISO8601 datetime/time strings to native temporal types; AshArcadic now wraps the
  bound comparison param in the matching Cypher constructor (`datetime()` for `:utc_datetime`/
  `:naive_datetime`/usec, `localtime()` for `:time`/usec) so `:datetime`/`:time` filters and keyset
  cursors compare correctly. `:date` is unaffected (kept a string). A COMPOUND temporal comparison
  (temporal attr vs a value-expression) now fails closed value-free (`UnsupportedFilter`) instead of
  silently returning `[]`.
- **Composite-typed sorts fail closed (Slice 11).** A keyset/`ORDER BY` over a `:map`/`:struct`/
  `:union`/`{:array, _}` attribute (no total order) is now rejected `UnsortableField` instead of
  silently mis-paging/mis-ordering.

### Security

- **Read-path value-free encode-gate (Slice 11).** A non-encodable value in a read filter literal (a
  raw non-UTF8 binary nested in a `:map`/`:list`) now fails closed value-free (`%QueryFailed{}` naming
  the failure class, never the bytes) at every read wire site (flat, aggregate/count, combination,
  traversal, vector-candidate) — closing the last surface of the `Jason.EncodeError` byte-leak class
  (AGENTS.md Rule 4) on the read path.

- **Vector search — dense kNN (Slice 10, Plan 1).** ArcadeDB dense vector similarity search is
  first-class: declare `vector_index :embedding, dimensions:, similarity:` in the `arcade` block
  (metadata + compile validation — the host creates the index via `Arcadic.Vector.create_dense_index`;
  no migration machinery), attach `AshArcadic.Preparations.VectorSearch` to a read action whose
  `:query_vector`/`:k` arguments drive the search, and read records ranked closest-first with the
  distance on `record.__metadata__[:vector_distance]`. Executes through the ArcadeDB SQL
  `vector.neighbors` path (separate from the Cypher engine). **Fail-closed multitenant:** `:context`
  runs the kNN in the tenant DB; `:attribute` SELF-INJECTS the tenant predicate (never trusting Ash's
  filter — a `:bypass` action cannot leak) and scopes via the native candidate-set `filter:`; a
  no-tenant search fails closed. Cross-tenant search is a deliberate two-part opt-in (Ash action
  `multitenancy :allow_global`/`:bypass` AND preparation `allow_global?: true`). Candidate cardinality
  is bounded by `max_vector_candidates` (default 10 000, config-overridable) — reject, never truncate.
  Params-only, value-free; `can?(:vector_search)` / `can?({:vector_search, :dense})` advertised; a
  `vector_search?` read-span telemetry tag.
- **Vector search — sparse + hybrid fusion (Slice 10, Plan 2).** Extends the vector slice with
  **sparse** (learned-sparse / BM25-style) kNN and **hybrid fusion**. Declare a `sparse_vector_index
  :name, tokens:, weights:` over a `(tokens, weights)` attribute pair (both stored, non-`sensitive`,
  array-typed — compile-verified); host-creates via `Arcadic.Vector.create_sparse_index`. Attach
  `AshArcadic.Preparations.VectorSearch` with `kind: :sparse` (arguments `:query_tokens`/
  `:query_weights`/`:k`) or `kind: :hybrid` with an `arms:` list of `{:dense, index}` |
  `{:sparse, index}` | `{:fulltext, property}` (≥2 arms; `fusion` `:rrf`/`:dbsf`/`:linear`). Sparse and
  hybrid results rank by `score` on `record.__metadata__[:vector_score]` (dense keeps `distance`).
  The full-text fuse arm ships now (host-created full-text index; its DSL declaration surface is a
  later slice). **Tenant scoping is identical to dense** — the self-injecting candidate-set scopes the
  sparse arm AND every hybrid arm including full-text (mutation-proven live: a `:bypass` sparse or
  hybrid-full-text action is still scoped by self-injection alone). A crafted/malformed stash fails
  closed value-free per kind. `can?({:vector_search, :sparse})` / `{:vector_search, :hybrid}`
  advertised; value-free `vector_kind` telemetry tag. **Sparse retro-index caveat (documented):** a
  sparse index does not cover rows created before it — create it before loading.
- **Query-scoped bulk writes + atomics (Slice 9, Plan 1).** `update_query`/`destroy_query`
  (`can?(:update_query)` / `can?(:destroy_query)` / `can?(:expr_error)`): a query-scoped bulk update or
  destroy compiles to ONE parameterized Cypher statement — the tenant predicate, caller filter, and
  changeset filter all ANDed into the WHERE — instead of Ash's per-row `:stream` fallback. An empty match
  is a no-op (`{:ok, []}`), never `StaleRecord` (bulk semantics differ from the single-row path). Bulk
  destroy with `return_records?: true` captures each row's properties BEFORE the delete
  (`… WITH n, properties(n) AS p DETACH DELETE n RETURN p`). Atomic expression updates
  (`change atomic_update(:field, expr(field + 1))`) push into Cypher `SET` via a new pure
  `AshArcadic.Query.Write` builder over `AshArcadic.Query.Expression`
  (`can?({:atomic, :update|:create|:upsert})`) — the RHS hydrated then translated, every literal bound;
  atomic `create_atomics` fold into EVERY create surface (single-row `create`, bulk `create`, and the
  upsert `ON CREATE SET`) and `atomics` into the upsert `ON MATCH SET`. A write to the multitenancy
  discriminator (atomic OR static), a `sensitive`/non-stored atomic TARGET (never plaintext into an
  encrypted-binary column), an empty SET, and a `sensitive`/non-stored/`:binary`/`:decimal`/relationship/
  aggregate atomic RHS all fail closed value-free.
  A `limit`/`offset`/`combination_of` on a query-scoped bulk write fails closed (a single `MATCH … SET`/
  `DELETE` cannot honor per-row paging; use `strategy: :stream`), as does a conditional after-batch hook on
  the action. Multitenancy stays fail-closed on every path (`:context` blank tenant → no statement;
  `:attribute` scoped by the WHERE predicate) — a fabricated cross-tenant attacker cannot cross tenants
  (mutation-proven). Write-path params (static + atomic-RHS literals) are JSON-encode-gated before the wire
  (a poisoned value fails closed value-free, never a byte-leaking crash). Read/write-span telemetry gains a
  value-free `matched` tag and `:update_query`/`:destroy_query` spans. Also advertises
  `can?({:filter_expr, <literal>})` so an all-literal filter/atomic that Ash constant-folds
  (`expr(100 + 1)` → `101`) is accepted (bound as a param).
- **Heterogeneous bulk update + multi-row bulk upsert (Slice 9, Plan 2).** `update_many`
  (`can?(:update_many)`): a heterogeneous bulk update — each record its own changes, via `Ash.update_many/4`
  with `strategy: :atomic` — compiles to one `UNWIND … MATCH … SET n += r.set[, <shared atomics>]` statement
  keyed by primary key (records absent from the graph are simply absent from the result). The group's shared
  `changeset.filter` (optimistic lock / atomic validation / policy) AND-composes onto the WHERE, fail-closed
  on an untranslatable filter (symmetric with the single-row `update`/`destroy` path). update_many scopes by
  the ToTenant-normalized tenant (matching the single-row path) and fails closed if one primary key matches
  more than one row (ArcadeDB enforces no PK uniqueness — sibling parity with the single-row cardinality
  guard). Multi-row bulk upsert
  (lifting the prior "MERGE is single-row" rejection): `UNWIND … MERGE … ON CREATE … ON MATCH …` upserts many
  rows in one statement — the merge key including the `:attribute` tenant discriminator so a cross-tenant
  primary-key collision creates a new tenant-local row instead of hijacking another tenant's (fail-closed,
  P4/D4-verified, mutation-proven). Atomic changes fold on BOTH upsert branches (`create_atomics` → ON CREATE,
  `atomics` → ON MATCH); the discriminator is never in the ON MATCH set (D3). `:bulk_create_with_partial_success`
  is **false** (D9 — ArcadeDB enforces a UNIQUE index built via SQL-DDL, but an `UNWIND` batch aborts
  whole-batch with no per-row attribution, so a bulk write is one atomic unit, never partial success).
  Multitenancy stays fail-closed on every path (`:context` blank tenant → no statement; `:attribute` scoped
  by the discriminator); every wire value is JSON-encode-gated value-free. Telemetry gains `:update_many`
  spans and a `bulk_upsert?` tag.
- **Combinations (Slice 8, Plan 2).** `combination_of` support
  (`can?(:combine)` / `can?({:combine, :base|:union|:union_all|:intersect|:except})`):
  native `UNION`/`UNION ALL` Cypher push-down — one `CALL { <branch> UNION[ ALL] <branch> } … RETURN n`
  statement — when every branch is union-family; an in-memory primary-key-keyed set-op fold when any
  `intersect`/`except` is present (ArcadeDB has no `INTERSECT`/`EXCEPT`, live-verified parse error), which
  fetches each branch's full filtered result set into the app before combining. Combinations return whole
  vertices (no field-projection `select`); the fold keys on the primary key. Multitenancy is enforced per
  branch: `:context` requires every branch to resolve to the SAME non-nil tenant database (else fail-closed
  value-free — a blank tenant or branches spanning databases are rejected); `:attribute` scoping rides the
  outer `query.filters` (the tenant predicate Ash injects on the outer combination query), applied by the
  native `CALL`-wrap `WHERE` and pushed into every branch on the in-memory path (so a cross-tenant PK
  collision can never enter the fold). An outer `distinct` over a combination keeps an engine-arbitrary
  representative per group (does not honor `distinct_sort` — the union output has no stable pre-collect
  order). Read-span telemetry gains `combination?` / `combination_types` / `combination_strategy`
  (`:native` | `:in_memory`) tags. A **per-branch `limit`/`offset`** routes the combination to the
  in-memory strategy (so the tenant filter applies to each branch before its limit; a spurious `offset: 0`
  default is a no-op). **Fails closed value-free** on combination shapes this slice does not support:
  per-branch `calculations`, a branch expression-calculation `sort`, a mid-chain `:base`, and — when the
  query runs on the in-memory path (any `intersect`/`except` or per-branch paging) — an
  expression-calculation outer `sort` or a lazy outer filter `:expression` (both are honored on the native
  path). Loading an aggregate or calculation ON a combination read also fails closed value-free (out of
  scope this slice). **Documented
  Ash-core limitation (not data-layer-fixable):** a standalone `Ash.count`/`Ash.sum`/`Ash.aggregate` OVER a
  combination silently drops the combination in Ash core (the aggregate action rebuilds the query without
  `combination_of`) and returns the un-combined base result — aggregate a combination by reading it and
  folding app-side.
- **Distinct (Slice 8, Plan 1).** `distinct`/`distinct_sort` support
  (`can?(:distinct)` / `can?(:distinct_sort)`): native Cypher DISTINCT-ON-subset
  (`WITH n.<f> AS __d0, collect(n)[0] AS n`), representative row chosen by `distinct_sort`
  (falling back to the query's `sort`, Ash's documented contract; with neither, the
  representative is engine-arbitrary and the order stage is elided); outer sort/paging apply
  after the dedup. Aggregates over a distinct query (`Ash.count`, page `count: true`,
  `sum`/`min`/…) fold the deduped representatives, never the raw rows. Fails closed
  value-free on a non-stored, `sensitive`, calculation, relationship-path, or non-atom
  distinct entry, and on any sort direction outside Ash's six qualifiers (`distinct_sort`
  reaches the data layer with no upstream validation; the same direction clamp now also
  guards the direct data-layer `sort/3` ingress); `distinct_sort` additionally rejects
  `:binary`/`:decimal` (unsortable storage), symmetric with the record sort path. Dedup is
  per-tenant under both multitenancy strategies. Read-span telemetry gains a `distinct?` tag.
- **Expression calculations (Slice 7).** Ash expression calculations are first-class:
  they **load** (computed in Elixir over the flat `RETURN n`, so sensitive fields stay
  app-decrypted), and **filter-on-calc**, **sort-on-calc**, and raw-attribute
  **filter-expansion** (`filter(res, a + b > 5)`) push down to Cypher via the new
  `AshArcadic.Query.Expression` translator (WHERE / ORDER BY). Supported: arithmetic
  (`+ - * /`, division forced float to match Ash), concat (`<>`), comparison, boolean,
  `if`/`cond` (→ `CASE`), `is_nil`,
  `string_downcase`/`string_length`/`length`/`string_trim`/`round` (`round/1` only), and
  `contains`/`string_starts_with`/`string_ends_with`; a comparison may carry a compound value
  expression on **either** side (`a + b > 5`, `a > b + 1`). A `sensitive` or non-stored field
  in a calc expression **fails closed value-free on all paths** (the data layer holds only
  ciphertext — use a module calc for a derived sensitive value); a **relationship-path** calc
  (`expr(author.name)`) fails closed value-free on all paths, including load (never routed
  through Ash's `authorize?: false` relationship-load fallback); un-mapped operators/functions
  (date/time, `fragment`, `type`) likewise fail closed value-free. All four Ash sort
  nil-placement qualifiers are honored, and a raising calc eval is caught + redacted value-free.
  Parity boundary: pushed filter/sort matches the loaded value except at non-natural
  declared-type coercions, `round/1` of negative half-integers, and division by zero (use a
  module calc there). Advertises the value-operator
  `can?({:filter_expr, …})` set plus `:expression_calculation` / `:expression_calculation_sort`.
  Module calculations and standalone `Ash.calculate` are unchanged.
- **Filter-ops hardening (Slice 6).** Value-comparison filters on a `sensitive`
  (app-side-encrypted binary) field now fail closed value-free (`%UnsupportedFilter{}`)
  instead of silently returning `[]` — `sensitive` is the "do not filter" contract, with
  `is_nil`/`not is_nil` (presence) allowed as a documented oracle. Value comparisons on
  non-stored (`skip`-ped/computed) fields likewise fail closed value-free (mirroring the
  sort rule); a `%Ref{}` in a non-first string-function argument fails closed value-free.
  A string function over a relationship path (e.g., `contains(rel.field, "x")`) is
  documented as an upstream Ash limitation — Ash 3.29.3's `scope_refs` raises `KeyError`
  before AshArcadic sees the filter; use a flat filter or load-then-filter pending the
  upstream fix. This also closes the Slice-5 sensitive-destination-FK relationship-load
  residual at load time.
- **Standard (attribute-FK) relationships (Slice 5).** `belongs_to` / `has_many` /
  `has_one` / `many_to_many` are first-class for AshArcadic-backed resources — an
  attribute FK stored as a vertex property (NOT a graph edge), loaded/aggregated via
  Ash's core batched-`IN` loader over the existing `run_query` (no new callback). Ships:
  the `{:filter_relationship, standard}` capability (value-keyed off `is_nil(rel.manual)`,
  so `belongs_to`/`m2m` — which carry no `:manual` field — are covered); a
  `ValidateRelationshipFk` compile-verifier (a `sensitive` join attribute fails closed,
  value-free); an `internal?` telemetry tag distinguishing relationship-filter nested reads;
  standard-rel aggregates via the Slice-4 fold (incl. `%Ash.ForbiddenField{}` field-policy
  fail-closed); `exists(rel, …)` and m2m loading (two-`IN` path), tenant-scoped. Manual
  `Traverse` relationships remain fail-closed for filtering (unchanged, regression-pinned).
- **Fail-closed relationship-filter authorization (Slice 5, security).** A source-on-related
  FILTER routes through Ash's separate-read IN-rewrite, which reads the destination
  `authorize?: false` — bypassing the destination's row policy and oracling field-policy-protected
  values (tenant isolation is unaffected). AshArcadic now **rejects** (`"not filterable"`, for
  every actor) filtering across a relationship whose destination carries any authorizer; loading
  and aggregates are unaffected. (Known limitation, **Ash-core, not data-layer-fixable:** the
  `exists(rel, …)` path is not gated by this guard — Ash decomposes a related `exists` into flat
  reads before the data layer sees it, and the one data-layer lever over-rejects Ash's own
  relationship-referencing read policies; the proper fix is an upstream Ash-core hook. See
  `usage-rules.md`. Filtering a source on a **many_to_many** related field is likewise unsupported —
  Ash rejects it (`"cannot access multiple resources…"`) because AshArcadic advertises no join; m2m
  loading and aggregates work.)
- **Filter-on-aggregate fails closed (Slice 5).** `filter(res, <aggregate> > n)` previously
  mis-translated to a non-existent stored property and silently returned `[]`; it now fails
  closed with a value-free `%UnsupportedFilter{}` (aggregate/calculation Refs are computed, not
  stored). A constant-folded boolean predicate (`exists` over an empty match set) now correctly
  translates to a `true`/`false` Cypher literal instead of erroring.

- AshArcadic data-layer foundation (Slice 1, Plan 1) — server-free: the
  `arcade do … end` DSL section + `AshArcadic.DataLayer.Info` introspection; the
  `Ash.DataLayer` behaviour skeleton (`can?/2` advertising `:multitenancy` only,
  `resource_to_query/2` building `%AshArcadic.Query{}`); the `AshArcadic.Client`
  behaviour; the `AshArcadic.Cast` type layer (storage-class serialization + flat
  ArcadeDB-row decode, no `$age64$` tag); the `AshArcadic.Multitenancy` tenant→
  database-name encoder (injective, ≤128 bytes, fail-closed value-free); the
  `EnsureLabelled` transformer (default label ← module name); five compile-time
  verifiers (label format, static database format, sensitive R1–R3, no-PK-in-skip,
  multitenancy discriminator not skipped/binary); the Splode error taxonomy
  (Create/Query/Update/UnsupportedFilter, value-free); and value-free telemetry
  spans with a metadata allowlist. Query/CRUD/transactions/traversal land in
  Plans 2–4.
- Project scaffold: packaging, `import_deps: [:ash]` formatter, `docs/CHARTER.md` +
  `AGENTS.md` context docs, and a documented `AshArcadic.DataLayer` placeholder.
  No data-layer implementation yet — see `docs/CHARTER.md` for the architecture and
  the open Stage-0 decision (physical multitenancy strategy).
- **Query + CRUD + multitenancy write path (Slice 1, Plan 2).** Query compilation:
  `%AshArcadic.Query{}` → parameterized Cypher (filter/sort/limit/offset). Filter
  push-down: eq/not_eq/gt/lt/gte/lte/in/is_nil + `contains`/`string_starts_with`/
  `string_ends_with` (→ `CONTAINS`/`STARTS WITH`/`ENDS WITH`); identifier-validated;
  value-free `UnsupportedFilter` for anything else. CRUD callbacks: `run_query`,
  `create`, `upsert` (native `MERGE`), `update`, `destroy`, `bulk_create`, plus
  `set_tenant`/`set_context`/`filter`/`sort`/`limit`/`offset`. Multitenancy write
  path: `:context` re-targets the database (fail-closed on a blank tenant);
  `:attribute` rides Ash-core's injected discriminator filter (cross-tenant
  update/destroy denied as `StaleRecord`). `Cast` `:time` (ISO8601) and `:decimal`
  (exact string) round-trip. Transactions/traversal land in Plans 3–4.
- **Transactions (Slice 1, Plan 3).** `can?(:transact)` now advertises transaction
  support; `transaction/4` / `in_transaction?/1` / `rollback/2` map Ash's data-layer
  transaction callbacks onto `arcadic`'s low-level session trio. The session is
  **owner-process-only** (a process-dictionary marker + lazily-opened session; Ash
  disables async inside a transaction and never transfers the marker to spawned
  tasks, so no data-layer op runs cross-process) and **lazy write-first** (the first
  write opens the session; a read before any write, and reads/writes on the
  transaction's own database, reuse it — read-own-writes). Single-database by design:
  a **cross-database write inside a transaction fails closed** with a value-free
  `:cross_database_transaction` error (an ArcadeDB session is bound to one database);
  a cross-database or pre-write read runs on its own conn (a read is not an atomicity
  hazard). All transaction error paths are value-free (no tenant-derived database
  name, session id, or Cypher escapes; a begin failure surfaces as a bare
  `:transaction_begin_failed`, a commit failure as `:transaction_commit_failed`).
  Adds a `:transaction` telemetry span (result `:commit` / `:rollback` / `:error`)
  and threads `in_transaction?` into every per-op span's metadata. **Closes the
  Plan-2 CV3/CV4 write-then-error-without-rollback residuals for `transaction? true`
  actions** — a duplicate-PK multi-row update (mutate-then-`UpdateFailed`) now rolls
  the multi-`SET` back atomically instead of leaving the mutation committed.
  A rollback that itself fails or raises during unwind is logged value-free (a static
  line, never the transport error's database-bearing message) and never masks the
  original error. A **failed commit** now rolls the session back before returning
  `:transaction_commit_failed`: a probe against live ArcadeDB confirmed a commit that
  fails with an MVCC `ConcurrentModificationException` leaves the session **open**
  server-side (retryable), so rolling it back frees it immediately instead of leaking it
  until idle expiry. Traversal lands in Plan 4.
- **Bounded graph traversal (Slice 1, Plan 4).** `AshArcadic.ManualRelationships.Traverse`,
  an Ash manual relationship emitting one parameterized `UNWIND $ids AS sid MATCH …
  RETURN` statement (bounded variable-length; `direction` `:outgoing`/`:incoming`/`:both`;
  required `max_depth`, no unbounded `*`). `:context` traversal is physically scoped to the
  tenant database; `:attribute` traversal scopes **every node on the bound path** via
  ArcadeDB's native predicate `ALL(x IN nodes(p) WHERE x.<attr> = $tenant)` — fail-closed on
  a blank tenant or on traversal between resources with different discriminators
  (`:mixed_attribute`). Params-only with identifier validation; value-free errors; a
  `:traverse` telemetry span (`row_count`/`destination_count`/`depth`). `can?(:traverse)`
  advertised. **Completes Slice 1** (the vertex-centric data layer).
- **Edge writes (Slice 2, Plan 1).** AshArcadic-backed resources can now write graph
  edges. An `edge` DSL entity in the `arcade do … end` block (name/label/direction/
  destination/properties + a `multiple?` primitive selector: `false` → idempotent
  `MERGE`, `true` → parallel `CREATE`). Two Ash change modules run as `after_action`
  hooks inside the action's transaction: `AshArcadic.Changes.CreateEdge`
  (`change {CreateEdge, edge:, to:}`) and `AshArcadic.Changes.DestroyEdge`. Both scope
  **both endpoints** (identity + tenant discriminator) in a `WHERE` *before* the
  MERGE/CREATE/DELETE rel-pattern via one shared `EdgeCypher` builder (anti-divergence)
  — a same-PK-in-both-tenants edge write/delete binds only the in-tenant node
  (cross-tenant hijack denied; integration-proven). CreateEdge stamps the `:attribute`
  discriminator onto `:attribute` edges, encode-gates the **full param map** (Rule 4 —
  a raw non-UTF8 binary nested in a `:map`/`:list` fails closed value-free before the
  DB touch), and enforces the **R4 sensitive-property runtime guard** (a `sensitive`
  edge property with no binary-storage-typed argument fails closed, value-free); a
  0-row create → `InvalidRelationship`, a mid-list failure rolls all edges back.
  DestroyEdge count-decodes the `<deleted>` echo — a 0-row delete (already-gone or
  cross-tenant) fails closed as `StaleRecord`. Compile-time guards: `ValidateEdge`
  (edge label + property-key identifiers) and the `ValidateSensitive` **R4** clause (an
  edge-property key naming a sensitive attribute requires a binary-storage-typed
  declared argument). Adds `Info.edges/1` and `:create_edge`/`:destroy_edge` telemetry
  spans (`properties?` added to the value-free allowlist). Plan 2 (traversal upgrade —
  `relationships(p)` edge scoping + the Option-B authorized read) is pending.
- **Traversal upgrade (Slice 2, Plan 2 — spec §7).** Makes the bounded traversal
  (`AshArcadic.ManualRelationships.Traverse`) edge- and authorization-correct.
  (1) **`relationships(p)` edge-property scoping**, DEFAULT-ON for `:attribute`: the
  path predicate now scopes every **edge** as well as every node
  (`ALL(r IN relationships(p) WHERE r.<attr> = $tenant)`, probe E4) — an out-of-band
  edge lacking the tenant stamp is *excluded* (fail-closed, not a cross-tenant
  reachability leak); the new manual opt **`scope_edges: false`** opts out for
  node-structure-only graphs. (2) **Option-B two-phase authorized read** (resolves the
  Plan-4 CV1 carry): the traversal becomes a tenant-scoped reachability primitive that
  returns destination PKs, then delegates all authorization/query concerns to a
  standard authorized `Ash.read` over those PKs — applying **row policy** (→ Cypher
  `WHERE`), **field policy** (redaction), and the relationship/caller **filter + sort +
  limit** by Ash's own read pipeline. A policy-denied destination is now dropped **even
  on the PK-only load**; the tenant boundary is enforced twice over (path predicate +
  the read's `:attribute` filter / `:context` database), both fail-closed. Destinations
  must have a single-attribute primary key (composite → fail-closed value-free). Adds
  `{:simple_sat, "~> 0.1"}` (the SAT solver `Ash.Policy.Authorizer` requires). **Slice 2
  is now feature-complete** (edge writes + traversal upgrade); closeout review pending.
- **Query aggregates (Slice 3, Plan 1).** The `run_aggregate_query/3` data-layer callback
  powers `Ash.count/sum/avg/min/max/first/list/exists?/aggregate` (incl. `uniq?`) and
  offset-pagination `count: true` over AshArcadic resources, **tenant-scoped fail-closed**
  (`:context` blank tenant → error, never a base-database read; `:attribute` rides Ash-core's
  injected discriminator filter). A new pure `AshArcadic.Aggregate` builds ONE parameterized
  Cypher statement per aggregate — each honoring its **own per-aggregate filter** (ANDed onto
  the tenant scope; an unpushable per-agg filter fails closed `UnsupportedFilter`, never a
  silent unscoped aggregate) — reusing the Slice-1 `Query`/`Filter`/`Cast`/`read_conn`
  primitives (no forked enforcement path). `{:query_aggregate, kind}` is advertised for
  count/sum/avg/min/max/first/list/exists (custom rejected); `{:aggregate,_}` /
  `{:aggregate_relationship,_}` / `{:lateral_join,_}` stay unsupported (ArcadeDB has no window
  functions and a manual traversal can't be pushed into an aggregate — use a standalone
  `Ash.aggregate`). **Empty (and all-null-field) sets decode to Ash's per-kind default, not
  ArcadeDB's:** `sum`/`avg`/`min`/`max`/`first` over a set with no non-null field values → `nil`
  (a `count(n.<field>)` non-null-count companion disambiguates ArcadeDB's `sum → 0`, matching
  Ash/SQL null-skipping semantics); `count → 0`; `list → []`; a caller `default_value` is
  honored. **Storage-class guard (fail-closed value-free):** `sum`/`avg` require numeric
  (`:integer`/`:float`) storage; `min`/`max`/`first` require order-preserving storage (reject
  `:binary` + `:decimal`, per D27); `list` rejects `:binary` (an encrypted/`sensitive`
  attribute would otherwise return ciphertext) — a rejected aggregate names only the field +
  kind, never a value. Adds an `:aggregate` telemetry span (`kinds` / `aggregate_count`).
- **Per-source traversal limits (Slice 3, Plan 2 — spec §7).** Two static opts on the
  `AshArcadic.ManualRelationships.Traverse` manual relationship — **`per_source_limit`**
  (a positive integer; default `nil` = unbounded) and **`per_source_offset`** (a non-negative
  integer; default `0`) — cap each source's reachable destinations at a per-source top-N,
  sliced `offset..+limit` by the relationship's own **sort**. The slice is applied
  **POST-authorization** (over the already row-policy-authorized, already-sorted Read-B
  destinations in `regroup`, never a DB-side `CALL{}` limit that would slice reachability
  before authz) — a policy-denied destination **never consumes a slot** (integration-proven on
  a fan-out star: denying a sibling yields the next-ranked survivor, not a short result). Ash
  rejects *dynamic* `limit`/`offset` on manual relationships, so these are static
  resource-declared opts; `per_source_limit` and `per_source_offset` are **rejected value-free
  on a `:one` relationship** (a single destination cannot be a top-N or be offset into).
  **Completes Slice 3.**
- **Traversal aggregates (Slice 4).** Declared aggregates —
  `count`/`sum`/`avg`/`min`/`max`/`first`/`list`/`exists` — over a manual `Traverse`
  relationship (`aggregates do count :descendant_count, :descendants end`) now compute over a
  node's **reachable subtree**, **POST-authorization in Elixir** (never a DB-side Cypher aggregate,
  which would count policy-denied nodes and double-count multi-path nodes). `add_aggregate/3`
  stashes the aggregate onto `%AshArcadic.Query{}`; `run_query/2` computes it over the just-read
  parents via ONE batched authorized `Ash.load` (Traverse's `UNWIND $ids` — not N+1), threading the
  **real `authorize?`/`actor`/`tenant`** (never `authorize?: false`), then a new thin
  `AshArcadic.TraversalAggregate` folds each source's authorized, node-deduped, tenant-scoped
  destinations (`guard_field` before every fold; fold wrapped value-free). A **policy-denied
  intermediate drops its entire subtree** (integration-proven, mutation-proven: `s→mid(denied)→deep`
  under a non-admin actor counts neither `mid` nor `deep`) and a **cross-tenant node is not counted**.
  `include_nil?` is **honored** for traversal `list`/`first` (a capability gain over the Slice-3 flat
  path, whose Cypher `collect` drops nulls). Empty/all-null-field sets decode to the aggregate's Ash
  default; the storage-class guard (`sum`/`avg` numeric; `min`/`max`/`first` order-preserving; `list`
  rejects `:binary`) is reused value-free — keyed off the **destination** resource's storage types
  (correct for cross-resource traverses, not just self-referential). A **field-policy-redacted**
  destination value (`%Ash.ForbiddenField{}` from Read B) fails the aggregate **closed** value-free —
  an actor cannot aggregate a field they are not permitted to read. `{:aggregate, kind}` /
  `{:aggregate_relationship, _}` now
  advertised; `{:aggregate, :unrelated}` / `{:aggregate, :custom}` stay refused (Ash rejects flat
  inline aggregates upstream). **Standalone `Ash.aggregate` over a relationship path is rejected
  value-free** (`run_aggregate_query/3` fails closed on a non-empty `relationship_path` — load the
  aggregate inline instead; the standalone cross-row collapse semantics are unresolved). Adds
  value-free `traversal_aggregate?`/`aggregate_kinds`/`aggregate_count` telemetry metadata.

### Fixed

- **`/review-autopilot` closeout (Slice 3, Plan 1, 2026-07-06).** Three correctness/leak gaps
  between the spec's intent and the shipped query aggregates:
  - **`include_nil?: true` silently dropped nulls** — a `list`/`first` aggregate with
    `include_nil?: true` ran plain `collect(...)` (which skips nulls). Now fails closed
    value-free (spec §6.5); null-preserving support remains a future capability.
  - **all-null-field aggregates bypassed the Ash default** — the empty-vs-zero companion was
    `count(n)` (counts rows), so an aggregate over a set whose field is null in every row
    returned ArcadeDB's raw value (`sum → 0`, `min → nil`) instead of the Ash default. The
    companion is now `count(n.<field>)` (non-null count), matching Ash/SQL null-skipping.
  - **`:first` sort by a non-atom field could leak** — an expression/calculation sort field
    raised a value-carrying `Protocol.UndefinedError`. Now rejected value-free before any
    identifier coercion (Rule 4).
- **`/review-autopilot` closeout (Plan 2, 2026-07-05).** Tenant-isolation and
  fail-closed hardening surfaced by the closeout review:
  - **`:attribute` upsert cross-tenant hijack** — the native `MERGE` matched on the
    primary key alone, so a same-PK upsert from another tenant matched and mutated
    the victim's row. The tenant discriminator now rides the MERGE identity
    (tenant-local match; a cross-tenant upsert creates its own row).
  - **`:context` read backstop** — the static `database` DSL option is now ignored
    for `:context` (it no longer pre-seeds `query.database` and defeats the
    fail-closed read on a blank tenant).
  - **JSON-encode leak** — a raw non-UTF8 binary nested in a `:map`/`:list` attribute
    is pre-checked on every write path and fails closed with a value-free error
    (previously the JSON encoder raised with the bytes in the message — a redaction
    breach).
  - **Bulk upsert** — a bulk `upsert? true` action now fails closed instead of
    silently emitting `CREATE` and producing duplicate rows.
  - Added end-to-end coverage for composite-primary-key updates.

### Notes

- `:decimal` range operators (`gt/lt/gte/lte`) are rejected (`UnsupportedFilter`) and
  `:decimal` is unsortable — ArcadeDB compares the exact-string wire form
  lexicographically; model money as integer minor units for range/sort. `:context`
  database names are operator-visible (use `tenant_database` to hash a classified
  tenant space). ArcadeDB `CONTAINS`/`STARTS WITH`/`ENDS WITH` are case-sensitive (a
  `:ci_string` attribute's case-insensitive semantics are not preserved).

[Unreleased]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v5.0.0...HEAD
[5.0.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v4.1.0...baselabs_ash_arcadic-v5.0.0
[4.1.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v4.0.0...baselabs_ash_arcadic-v4.1.0
[4.0.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v3.3.0...baselabs_ash_arcadic-v4.0.0
[3.3.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v3.2.0...baselabs_ash_arcadic-v3.3.0
[3.2.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v3.1.0...baselabs_ash_arcadic-v3.2.0
[3.1.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v3.0.0...baselabs_ash_arcadic-v3.1.0
[3.0.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v2.1.0...baselabs_ash_arcadic-v3.0.0
[2.1.0]: https://github.com/baselabs/ash_arcadic/compare/baselabs_ash_arcadic-v2.0.0...baselabs_ash_arcadic-v2.1.0
[2.0.0]: https://github.com/baselabs/ash_arcadic/compare/v1.5.0...baselabs_ash_arcadic-v2.0.0
[1.5.0]: https://github.com/baselabs/ash_arcadic/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/baselabs/ash_arcadic/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/baselabs/ash_arcadic/compare/v1.2.3...v1.3.0
[1.2.3]: https://github.com/baselabs/ash_arcadic/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/baselabs/ash_arcadic/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/baselabs/ash_arcadic/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/baselabs/ash_arcadic/compare/v1.0.0...v1.2.0
[1.1.0]: https://hex.pm/packages/ash_arcadic/1.1.0
[1.0.0]: https://github.com/baselabs/ash_arcadic/compare/v0.2.0...v1.0.0
[0.2.0]: https://github.com/baselabs/ash_arcadic/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/baselabs/ash_arcadic/releases/tag/v0.1.0

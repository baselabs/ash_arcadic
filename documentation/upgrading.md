<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Upgrading

AshArcadic follows [Semantic Versioning](https://semver.org). Within a major version, a release
is a compatibility commitment for the documented surface: the `arcade do … end`
/ `replicant do … end` DSL options, the `AshArcadic.Client` behaviour, the
error structs, the telemetry event names + metadata allowlist, and the config
knobs. Breaking changes ship as a new major with an entry here.

## 2.x → 3.0.0

### Attribute sources

A stored attribute now uses its Ash `source:` as its ArcadeDB property name.
Earlier versions used the attribute name even when a different source was declared.
Ash actions, relationship declarations, expressions, and backfill calls continue to
use attribute names.

Before upgrading a graph with renamed sources, pause reads and writes and take a
consistent backup. For every affected vertex type in every database, migrate the
old property to its declared source. Include properties used as primary keys,
identities, relationship keys, and tenant discriminators. Migrate the discriminator
stamps on edges created by AshArcadic as well. Check for conflicting values under
the destination property name before copying. Recreate constraints and indexes,
including vector and full-text indexes, over the new properties and update any raw
Cypher or host migrations that reference them. Verify the migrated graph, then
resume traffic with the new version.

### Backend errors

Handle `AshArcadic.Errors.BackendFailed` under `Ash.Error.Unknown` for operational
failures that previously appeared under `Ash.Error.Invalid`. Malformed stored
values are reported through the action's error result.

### Option validation

Vector search preparations, edge changes, traversal relationships, and the CDC
sink check their named options. Fix misspelled keys and pass values of the declared
types. For each edge change, declare the edge and the destination argument named
by `to:` on the action. A declared argument with a nil or empty value still means
there are no destinations to change.

## 2.0.x → 2.1.0

The optional CDC sink now accepts Replicant 2 as well as 1.6. A host can stay on
Replicant 1.6; nothing changes for it. To move a CDC host to Replicant 2:

1. Verify that the PostgreSQL source runs major version 15 through 19. Replicant 2
   refuses other versions before creating a replication slot.
2. If the host calls Replicant directly with `decoder: :wal2json`, migrate the slot
   and checkpoint using the [Replicant migration guide][replicant-wal2json-migration].
   `AshArcadic.Replicant.Pipeline` uses pgoutput.
3. Move the host's own Replicant requirement to `~> 2.0`. In the host project,
   update the lock and compile:

   ```console
   mix deps.update ash_arcadic replicant && mix compile
   ```

[replicant-wal2json-migration]: https://github.com/baselabs/replicant/blob/baselabs_replicant-v2.0.0/docs/adr/0010-postgresql-server-support.md#wal2json-migration

## 1.5.x → 2.0.0

Hybrid full-text arms now name a `full_text_index` declaration. To migrate an arm
that used `{:fulltext, :body}`, declare `full_text_index :document_text, properties: [:body]`
in the resource's `arcade` block and change the arm to `{:fulltext, :document_text}`.
Keep the existing physical index over `body`. For a composite index, declare the properties
in the same order as the physical index. If the host also pins `arcadic`, move its requirement
to `~> 2.1`.

### Stored attribute values

2.0.0 dumps values through the declared Ash type before encoding them for ArcadeDB.
Reads decode the wire representation and then load it through the same Ash type.
The table describes stored properties for types whose native dump affects their wire form.
NewTypes inherit these forms when they delegate the corresponding callbacks.

| Type or storage class | 1.5.0 property | 2.0.0 property | Can the property alone distinguish the versions? |
|---|---|---|---|
| Non-nil `:term` | Binary input became base64 of the raw bytes. Temporal structs became ISO strings and decimals became normal decimal strings. Other terms used their JSON representation if the transport and server accepted it, including text for non-boolean atoms. | Base64 of the Erlang external term format, regardless of the input's type. | Non-string JSON is legacy, but JSON can lose information about the original term. A string can be legacy atom text, base64 of legacy raw bytes, or a 2.0.0 external term. |
| Arrays of `:term`, including nested arrays | JSON list, with raw JSON encoding of its leaves. Binary leaves needed to be JSON text. | Each non-nil term leaf is base64 of its Erlang external term format. | A non-string leaf rules out 2.0.0. Text can overlap, and JSON can lose the original term's shape. |
| Scalar `:binary` and `:url_encoded_binary` | Standard base64 of raw bytes. | Same standard base64. | Identical. These built-ins, including when used for ciphertext, need no rewrite. |
| Arrays of `:binary` or `:url_encoded_binary`, including nested arrays | Raw text leaves in JSON lists. Bytes that could not be encoded as JSON text could not be written. | Standard base64 per binary leaf, recursively. | A non-base64 leaf rules out 2.0.0. Valid base64 can also be literal legacy text. |
| Plain `:map` and map arrays | Canonical JSON text for a map, or per element of a one-dimensional array. Nested arrays passed through as raw JSON, which newer servers rejected if they contained maps. | Canonical JSON text per map, recursively through arrays. | A raw map differs from its encoded form. Canonical strings for unchanged maps are identical. |
| `:map` with typed fields and `:struct` | The runtime map or the struct's Jason representation as JSON text, without embedded field dumps. A struct without an encoder could not be written. | Canonical JSON of a map with fields dumped to the Ash embedded format. For example, a `:binary` field becomes base64. | Both versions can store the same JSON text with different meanings for a typed field. |
| `:keyword` | The non-empty keyword list contained tuples, which Jason cannot encode. An empty list could be stored as `[]`. | Canonical JSON text of a field map with embedded values. | Yes for an empty legacy list. A non-empty keyword with no stored value must be recovered from its source. |
| `:tuple` | Jason cannot encode an Elixir tuple. A normal declared tuple value could not be stored. | Canonical JSON text of a named field map with embedded values. | There is no old property for a tuple whose write failed. |
| `:union` | `Ash.Union`'s Jason encoder emitted the member's JSON value as text, without the union's storage discriminator. | Canonical JSON text of the embedded member in the declared storage shape, typically a `type`/`value` map or a map with the configured tag. | Sometimes. The old member can itself have the new map's shape, and the old wire value may have lost the member identity. |
| `:atom` with boolean atoms | JSON booleans for `true` and `false`. Other non-nil atoms became text. | Text for every non-nil atom. | Yes for booleans. Other atoms have the same representation. |
| `:vector` | A standard `Ash.Vector` struct had no Jason encoder, so the typed writer could not store it. Hosts may have written numeric lists directly. | A list of floats. | A manually written list may already have the current representation. |
| Custom types, including custom NewTypes | The runtime value encoded according to its shape and storage class, without calling `dump_to_native/3`. | The declared native dump encoded according to the storage class, including custom embedded dumps inside composite types. | Type-dependent. A value from either format can be a valid value in the other. Custom binary types can change even when the scalar base64 encoding stays the same. |

Missing and null properties need no rewrite. The backfill compares every selected non-null
property against independently known values and fails closed when that evidence is missing
or disagrees with the live value. For example, `["YWJj"]` can represent 1.5.0 bytes
`"YWJj"` or 2.0.0 bytes `"abc"`. Reuse the same snapshot on retries and subsequent runs.

1. Pause application and CDC writes. Keep a consistent backup and capture the old property
   values keyed by `elementId(n)`, which ArcadeDB returns as a RID string. Keep evidence
   scoped by database, resource, and tenant. For shapes that lost type information, obtain
   the original typed values from the host's source of truth before changing versions.
2. Upgrade the dependency, then run the backfill from trusted maintenance code before
   resuming application traffic. For example, these two snapshot entries describe the
   old property values of one record:

   ```elixir
   snapshot = %{
     {"#12:7", :blobs} => {:legacy, ["YWJj"]},
     {"#12:7", :payload} => {:ok, "YWJj", "abc"}
   }

   source = fn rid, attribute -> Map.get(snapshot, {rid, attribute}, :unknown) end
   fields = [:blobs, :payload]
   opts = [tenant: "east", batch_size: 100, source: source]

   {:ok, %{scanned: 1, records: 1, properties: 2}} =
     AshArcadic.StoredValueBackfill.run(MyApp.Document, fields, [dry_run?: true] ++ opts)

   {:ok, %{scanned: 1, records: 1, properties: 2}} =
     AshArcadic.StoredValueBackfill.run(MyApp.Document, fields, opts)

   {:ok, %{scanned: 1, records: 0, properties: 0}} =
     AshArcadic.StoredValueBackfill.run(MyApp.Document, fields, opts)
   ```

   In a larger migration, use an indexed snapshot lookup. `{:legacy, old_property}`
   recovers numeric and boolean built-in term values (including in arrays) and raw text
   in arrays of built-in binary types. Return `{:ok, old_property, typed_value}` for
   other shapes, including custom NewTypes. For a row independently known to be current,
   supply its known current property and typed value. Return `:unknown` when evidence is
   unavailable. A dry run checks the same evidence and counts changes without writing.
   `:source_required` means the evidence was missing or insufficient,
   and `:source_mismatch` means the live value matched neither the supplied property nor
   the expected 2.0.0 property.
3. Run once per resource and per tenant for both `:attribute` and `:context` multitenancy.
   Omit `:tenant` for a resource without multitenancy. Use `:context` when the resource's
   client needs routing context. The tenant discriminator must keep its stored representation
   across the upgrade. The backfill refuses to rewrite it. Each page commits independently,
   so retry with the same snapshot if a later page fails. After verifying the counts and
   reads through Ash, resume application and CDC writes.

## 1.4.x → 1.5.0

Three dependency floors rise; no ash_arcadic API changes.

- **`ash` must be 3.38.1 or later** (was `~> 3.11`). 3.38.1 closes GHSA-m5v6-3qwf-6w9r
  (code execution and SQL injection through a forged keyset pagination cursor) and
  GHSA-rwmx-99mc-qr2x (`Ash.Type.Keyword` skipping its field types' input validation). If your
  host pins `ash` below 3.38.1, raise it.
- **CDC hosts:** `replicant` moves to `~> 1.6` (was `~> 1.5.1`), still optional. replicant 1.6
  requires Postgrex `~> 0.23`, which clears password and SSL options from the connection
  process after connect. Move your own `{:replicant, ...}` to `~> 1.6`.
- **CDC hosts:** `db_connection` (which replicant's Postgrex brings in) must be 2.10.3 or
  later, which closes EEF-CVE-2026-133555 (code execution via the `:log` option of forged
  `DBConnection.Stream` structs). Hosts without replicant are unaffected.

After upgrading, run:

```console
mix deps.update ash ash_arcadic && mix compile
```

A CDC host also unlocks the replicant chain, whose floors moved:

```console
mix deps.update ash ash_arcadic replicant postgrex db_connection && mix compile
```

## 1.3.x → 1.4.0

ash_arcadic now depends on arcadic `~> 2.0`. arcadic 2's breaking changes are all in its
optional Bolt transport, which ash_arcadic does not use, so the data layer, the CDC sink
and every documented option behave as in 1.3.

- **If your host also lists `arcadic`** in its own deps, move it to `~> 2.0`.
- **If your own code uses arcadic's Bolt transport**, follow the Breaking section of
  [arcadic's 2.0.0 changelog](https://github.com/baselabs/arcadic/blob/main/CHANGELOG.md):
  replace the `boltx` dependency with `db_connection` at the version arcadic requires, and
  match arcadic's own Bolt value types.
- arcadic 2 requires Elixir 1.16 or later; ash_arcadic's own floor (1.18) is unchanged.

After upgrading, run:

```console
mix deps.update ash_arcadic arcadic && mix compile
```

## 1.2.x → 1.3.0

Only hosts that use the CDC sink are affected; the data layer itself is unchanged.

- **`replicant` floor is now `~> 1.5.1`** (was `~> 1.2`), still `optional: true`.
  replicant 1.5.0 makes snapshot reads respect publication column lists and row
  filters; on older versions a snapshot could mirror unpublished columns and
  filtered-out rows into ArcadeDB. A CDC host that pins `replicant` itself moves to
  `~> 1.5.1` in lockstep.
- **If your own code calls replicant directly**, review
  [replicant's changelog](https://github.com/baselabs/replicant/blob/main/CHANGELOG.md)
  from 1.3.0: `Replicant.lsn_from_string/1` returns `{:ok, lsn} | {:error, :invalid_lsn}`
  instead of raising. The `AshArcadic.Replicant.*` sink surface is unchanged.
- CI now runs the live suite against ArcadeDB 26.11.1 (was 26.8.1).

After upgrading, run:

```console
mix deps.update ash_arcadic replicant && mix compile
```

## 1.1.x → 1.2.0

Adapts to the ArcadeDB 26.10 server line (all changes probed live against both
26.8.1 and 26.10.2) and to arcadic 1.2's typed transport errors.

- **`arcadic` floor is now `~> 1.2`.** Unencodable param values now surface as
  the typed, value-free `ArcadeDB error (invalid_params)` class at the wire
  (arcadic 1.1 raised `Jason.EncodeError` with the bytes in the message);
  AshArcadic's pre-wire encode gates still fire first and name the offending
  attribute wherever they cover the path.
- **Temporal comparisons wrap both sides.** ArcadeDB 26.10 stopped coercing
  stored ISO8601 strings to native temporals, which silently inverted the 1.1
  fix's behavior on new servers. Filters and keyset cursors now render
  `datetime(n.at) > datetime($p)` (and `localtime()` for `:time`), correct on
  every supported server version. No action needed from you.
- **`:map` attributes store as canonical JSON strings.** ArcadeDB 26.10
  enforces the openCypher property-value rule (a map-valued property write is
  rejected 400 `InvalidPropertyTypeException`), so `:map` (and
  `{:array, :map}`) values ride the wire as a canonical JSON string — legal on
  every supported server, order-insensitively comparable, and free of the old
  32-level nesting cap. Rows written by ≤1.1 on a ≤26.9 server still read
  back; **equality/`in` filters on `:map` match new-format rows only** —
  re-write legacy rows once if you rely on map equality.
- **Edge writes scope tenancy per endpoint.** An `:attribute`-multitenant
  DESTINATION behind a global (non-multitenant) source is now scoped by its
  own discriminator and requires a tenant (previously such an edge write bound
  the destination by bare PK — a cross-tenant write hole; treat any workload
  that relied on that shape as unintended behavior now correctly rejected).
  Each endpoint's bound value is its own `parse_attribute(to_tenant)`
  serialization, so edge writes against custom-parse resources now MATCH
  stored rows (previously they failed whole under a non-default
  `parse_attribute`).
- **New Replicant compile verifier.** A mirror resource not on the AshArcadic
  data layer now fails at compile instead of halting at sink runtime. (A
  `sensitive` attribute outside `replicant skip` still compiles — a graph-only
  sensitive attribute is valid; the runtime `:sensitive_plaintext` halt covers
  arriving columns.)
- **Snapshot watermark writes are monotonic by construction** (a repeated
  snapshot LSN can never regress the durable checkpoint; a corrupt stored
  watermark self-heals on the next snapshot).

After upgrading, run:

```console
mix deps.get && mix compile
```

## 0.2.x → 1.0.0

No application-code changes are required. The release moves the dependency
floors to the stabilized transports and formalizes what was already shipped:

- **Elixir floor is now `~> 1.18`** (was `~> 1.15`). The ash 3.32 dependency chain
  (crux/reactor → `ex_ast ~> 1.18`) will not build below 1.18 on a fresh resolution.
  CDC hosts additionally need `replicant`'s own floor: Elixir `~> 1.20.3`.
- **`arcadic` floor is now `~> 1.0`** (was `~> 0.7.1`). The 1.0 transport is
  API-compatible with the surface AshArcadic uses — the full integration suite
  passes unchanged against it. If your own code calls `arcadic` directly,
  review [arcadic's changelog](https://github.com/baselabs/arcadic/blob/main/CHANGELOG.md).
- **`replicant` floor is now `~> 1.2`** (was `~> 0.3`), still `optional: true`.
  A CDC host that pins `replicant` itself should move to `~> 1.2` in lockstep.
  The `AshArcadic.Replicant.*` sink surface (extension options, sink/checkpoint/
  pipeline wiring, effect-once contract) is unchanged.
- The `Arcadic.connect/3` you build in your client module is unchanged; the
  data layer consumes it as-is.

After upgrading, run:

```bash
mix deps.get && mix deps.update ash_arcadic arcadic replicant
```

### Added `replicant` after a non-CDC build?

The CDC subtree compiles only when `replicant` is present, and the compile gate
creates no dependency edge — so an existing build does not automatically
recompile. One-time dance:

```bash
mix deps.get && mix deps.clean ash_arcadic --build && mix compile
```

Until then the missing modules surface as a loud
`AshArcadic.Replicant.Apply … is undefined` — never a silent gap.

## 0.1.x → 0.2.0

0.2.0 was purely additive (the optional CDC sink). No breaking changes;
see [CHANGELOG.md](../CHANGELOG.md).

## Configuration knobs (stable across 1.x)

| Key | Default | Meaning |
|---|---|---|
| `config :ash_arcadic, :write_conflict_retries` | `5` | Client-side attempts for optimistic-lock write conflicts; `1` disables the client retry layer |
| `config :ash_arcadic, :max_vector_candidates` | `10_000` | `:attribute` vector-search candidate-set ceiling (fails closed) |

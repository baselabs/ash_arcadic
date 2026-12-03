<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Upgrade AshArcadic

Use this guide to upgrade a deployed AshArcadic application and migrate
any older storage or action forms it uses. See
[Compatibility](../topics/about-ash-arcadic/compatibility.md) for dependency
constraints and the [changelog](../../CHANGELOG.md) for release history.

## Primary-key indexes

If your latest snapshot includes the tenant discriminator in a primary-key
index, generate a replacement before deploying the updated application. See
[Attribute tenancy](../topics/resources/multitenancy.md#attribute-tenancy) for
the current index shape.

```sh
mix ash.codegen enforce_primary_keys
mix ash.migrate
```

If migration reports `duplicate_index_keys`, use the reported type to find rows
that share the same complete primary key. Resolve collisions according to
your application's data rules, including any references to changed keys.
Run `mix ash.migrate` again.

The preflight reports schema type names and leaves the old index in place if
it finds duplicates. Rollback recreates and verifies that index before
removing the primary-key-only index.

## Identity indexes

If codegen names an identity with a nullable field in a composite index, review the
[identity index rules](generate-migrations.md#identity-indexes). When the application requires
every indexed field, populate missing values before declaring the fields required. To keep the
fields nullable, add the identity's name to `skip_unique_indexes` in the resource's `arcade`
block and arrange application-owned enforcement for complete keys.

Keep the existing migrations and snapshots. Generate and review the next migration, then apply
and verify it. When skipping an identity, the migration drops its previously generated index.

```sh
mix ash.codegen update_identity_indexes
mix ash.migrate
mix ash_arcadic.verify
```

Rolling back restores the legacy index. Resolve any partially null duplicate keys before
rolling back.

## Attribute sources

If the graph stores a property under its Ash attribute name and the attribute
declares a different source, migrate the property to that source. See
[Resource and property names](../topics/resources/resources.md#resource-and-property-names).

1. Pause reads and writes and take a consistent backup.
2. For each affected vertex type in every database, check the destination
   property for conflicting values and copy the old property to the
   declared source. Include primary keys, identities, relationship keys, tenant
   discriminators, and discriminator stamps on AshArcadic edges.
3. Recreate constraints and indexes, including vector and full-text indexes,
   over the new properties. Update any raw Cypher or host migrations that
   reference the properties.
4. Verify the migrated graph, deploy the updated application, and resume traffic.

## Backend errors

Update error handlers that expect operational failures under `Ash.Error.Invalid`.
See [Backend failures](troubleshooting.md#backend-failures) for the current
error classes.

## Context tenants

Set a tenant on every operation against a context-tenanted resource. See
[Context tenancy](../topics/resources/multitenancy.md#context-tenancy) for
how the resource resolves its database.

## Option validation

Vector search preparations, edge changes, traversal relationships, and the CDC
sink check their named options. Fix misspelled keys and pass values of the declared
types. Resolve duplicate edge and search index declarations and validate
resource and edge labels against the identifier rules.

For each edge change, declare the edge and the destination argument named
by `to:` on the action. See [Write edges](../topics/resources/relationships.md#write-edges)
for how edge changes read that argument.

## CDC hosts

Update the application's direct `replicant` dependency to the range in
[Compatibility](../topics/about-ash-arcadic/compatibility.md). Use the
[connection options form](../topics/replication/cdc.md#start-replication)
when starting the pipeline. Keep the existing slot and checkpoint to resume
replication.

If the application calls `Replicant.start_link/1` directly or subscribes to
Replicant connection events, follow Replicant's
[upgrade guide](https://hexdocs.pm/replicant/4.0.0/upgrade.html) for start option
and backpressure alert changes.

## Hybrid full-text index declarations

If a hybrid arm names a standalone property, declare a `full_text_index`
over that property in the resource's `arcade` block. Change the arm to
reference the index name. For example, change `{:fulltext, :body}` to
`{:fulltext, :document_text}` after declaring
`full_text_index :document_text, properties: [:body]`. Keep the existing
physical index if its properties and order match.

## Stored attribute values

When migrating properties written in the legacy format, use this table to decide which
fields need a backfill. Compare their stored properties to the current
[stored representation](../topics/resources/resources.md#stored-values).
NewTypes inherit these forms when they delegate the corresponding callbacks.

| Type or storage class | Legacy property | Current property | Can the property alone distinguish the formats? |
|---|---|---|---|
| Non-nil `:term` | Base64 of the raw bytes for binary input, ISO strings for temporal structs, decimal strings for decimals, and JSON for other accepted values. | Base64 of the Erlang external term format for any value. | Non-string JSON indicates legacy storage and can lose the original term's shape. A string can represent a legacy atom, legacy base64 bytes, or a current external term. |
| Arrays of `:term`, including nested arrays | JSON list with raw JSON leaves. Binary leaves require JSON text. | Each non-nil term leaf is base64 of its Erlang external term format. | Non-string leaves indicate legacy storage. Text can overlap and JSON can lose the original term's shape. |
| Scalar `:binary` and `:url_encoded_binary` | Standard base64 of raw bytes. | Same standard base64. | Identical. These built-ins, including when used for ciphertext, need no rewrite. |
| Arrays of `:binary` or `:url_encoded_binary`, including nested arrays | Raw text leaves in JSON lists. Bytes outside JSON text cannot be stored this way. | Standard base64 per binary leaf, recursively. | A non-base64 leaf indicates legacy storage. Valid base64 can also be literal legacy text. |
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
or disagrees with the live value. The property `["YWJj"]` can represent legacy bytes
`"YWJj"` or current bytes `"abc"`. Reuse the same snapshot on retries and subsequent runs.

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
   opts = [tenant: tenant, batch_size: 100, source: source]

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

   `:source_required` means the evidence is missing or insufficient,
   and `:source_mismatch` means the live value matches neither the supplied property nor
   the expected current property.
3. Run once per resource and per tenant for both `:attribute` and `:context` multitenancy.
   Omit `:tenant` for a resource without multitenancy. Use `:context` when the resource's
   client needs routing context. The tenant discriminator must keep its stored representation
   across the upgrade. The backfill refuses to rewrite it.
4. Retry with the same snapshot if a later page fails. Each page commits independently.
   Verify the counts and reads through Ash, then resume application and CDC writes.

## Migrate scalar decimals

Scalar decimal properties use [ordered keys](../topics/queries/reads.md#scalar-decimal-storage).
Re-encode existing scalar decimal properties, including typed edge properties,
before starting a new application version. Attribute-based tenant identifiers
must use stable storage. Migrate a decimal tenant discriminator to a supported
type under the old version while preserving each tenant's identity.

1. Pause reads, writes, and CDC consumers on every serving route. Preserve the
   CDC checkpoint, take a consistent backup, and capture the old property bytes
   by database, resource or edge, tenant, RID, and field. Inventory physical
   aliases, external labels and indexes, primary keys, and unique identities.
2. Run trusted maintenance code with the upgraded dependency. Dry-run
   `AshArcadic.StoredValueBackfill.run/3` on every resource and tenant route.
   For a decimal edge, also pass `edge: edge_name` and select its declared
   property names. Use the same routing context as the application. Supply
   `{:legacy, old_text}` for built-in decimals, or
   `{:ok, old_text, typed_value}` for a custom type. The backfill validates the
   whole legacy spelling and checks that typed evidence encodes the same value.
3. The dry run and backfill refuse collisions before writing. They check the
   complete index scope, including other tenants on the same route and already
   converted keys, for automatic single-type unique LSM indexes declared on the
   selected label. Coverage includes string, boolean, numeric primitive, and
   link key components. Use a connection that can read the whole index.
   Check prospective tuples separately for other indexes, including inherited
   and manual indexes, and for indexes whose other components are also being
   re-encoded. Check snapshot coverage by RID, including expected non-null
   values. Resolve malformed data, unsupported routes, and collisions under
   the application's identity rules before starting any rewrite.
4. Run the same backfill with `dry_run?: false`. Each page commits independently.
   If a page fails or its commit reply is lost, keep serving traffic offline
   and retry with the original evidence. The backfill skips already converted
   values that match that evidence.
5. Require zero changes on a second pass and verify RID coverage, schema and
   indexes, and numeric reads. For managed history, generate an explicit
   migration with `mix ash_arcadic.generate_migrations --name ordered_decimals --allow-data-change`.
   The encoding-only change keeps the existing `STRING` declarations and
   indexes. Its up step checks for canonical values through the migration
   connection. Author the reverse step and its preflight if the deployment
   supports reversal. Apply through `mix ash.migrate` or
   `AshArcadic.Schema.migrate_all/1` before resuming traffic and CDC.
6. For an interrupted migration, verify its recorded direction and database
   effects before calling `Arcadic.Migrator.resolve/4` in the same namespace.
   Restore the backup or reverse from verified old bytes before starting the
   old application. Canonical values cannot recover display scale or zero
   sign. If new writes occurred, account for them before restoring old bytes
   or refuse reversal when that evidence is unavailable.

## Migrate embedded maps

Check for map properties stored as embedded documents. They still read
through Ash, while equality and membership filters match the canonical
JSON representation. Read and rewrite each affected row through Ash
before relying on these predicates.

## Update dependencies

Align any direct dependency pins with the
[compatibility table](../topics/about-ash-arcadic/compatibility.md). In the
host application, update the affected locks, then compile.

```console
mix deps.update ash_arcadic ash arcadic
mix compile
```

For a CDC host, include `replicant`, `postgrex`, and `db_connection` in
the update when changing their requirements. AshArcadic's pipeline uses pgoutput.
If the host uses Replicant directly with wal2json, follow
[Replicant's decoder migration guide](https://github.com/baselabs/replicant/blob/baselabs_replicant-v2.0.0/docs/adr/0010-postgresql-server-support.md#wal2json-migration).

Hosts using Arcadic's Bolt transport directly should review
[Arcadic's changelog](https://github.com/baselabs/arcadic/blob/main/CHANGELOG.md)
for its dependency and value-type changes.

If the application adds CDC to an existing non-CDC build, follow
[Add the optional dependency](../topics/replication/cdc.md#add-the-optional-dependency).

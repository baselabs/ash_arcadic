<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Upgrade AshArcadic

Use this guide to migrate an existing graph and application before upgrading
AshArcadic. Review the steps for any older storage or action forms the
application still uses. See [Compatibility](../topics/about-ash-arcadic/compatibility.md)
for dependency constraints and the [changelog](../../CHANGELOG.md) for releases.

## Primary-key indexes

If your generated schema includes the tenant discriminator in a primary-key
index, follow [Upgrade primary-key indexes](generate-migrations.md#upgrade-primary-key-indexes-for-attribute-tenancy)
before deploying the updated application.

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

If you upgrade from 2.x and declare any attribute sources, migrate the graph
properties to the declared sources. See [Resource and property names](../topics/resources/resources.md#resource-and-property-names).

Before upgrading a graph with renamed sources, pause reads and writes and take a
consistent backup. For every affected vertex type in every database, migrate the
old property to its declared source. Include properties used as primary keys,
identities, relationship keys, and tenant discriminators. Migrate the discriminator
stamps on edges created by AshArcadic as well. Check for conflicting values under
the destination property name before copying. Recreate constraints and indexes,
including vector and full-text indexes, over the new properties and update any raw
Cypher or host migrations that reference them. Verify the migrated graph, then
deploy the updated application and resume traffic.

## Backend errors

Handle `AshArcadic.Errors.BackendFailed` under `Ash.Error.Unknown` for operational
failures that previously appeared under `Ash.Error.Invalid`. Malformed stored
values are reported through the action's error result.

## Context tenants

A resource with `:context` multitenancy rejects a `nil` or empty tenant before it
calls `tenant_database`. Reads and query-scoped writes return Ash's tenant-required
error instead of reaching the database. Set a tenant on every such action.

## Option validation

Vector search preparations, edge changes, traversal relationships, and the CDC
sink check their named options. Fix misspelled keys and pass values of the declared
types. Resolve duplicate edge and search index declarations and validate
resource and edge labels against the identifier rules. For each edge change, declare the edge and the destination argument named
by `to:` on the action. A declared argument with a nil or empty value still means
there are no destinations to change.

## Hybrid full-text index declarations

If a hybrid arm names a standalone property, declare a `full_text_index`
over that property in the resource's `arcade` block. Change the arm to
reference the index name. For example, change `{:fulltext, :body}` to
`{:fulltext, :document_text}` after declaring
`full_text_index :document_text, properties: [:body]`. Keep the existing
physical index if its properties and order match.

## Stored attribute values

When migrating properties written by 1.5.0, use this table to decide which
fields need a backfill. Compare their stored properties to the current
[stored representation](../topics/resources/resources.md#stored-values).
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
   `:source_required` means the evidence was missing or insufficient,
   and `:source_mismatch` means the live value matched neither the supplied property nor
   the expected current property.
3. Run once per resource and per tenant for both `:attribute` and `:context` multitenancy.
   Omit `:tenant` for a resource without multitenancy. Use `:context` when the resource's
   client needs routing context. The tenant discriminator must keep its stored representation
   across the upgrade. The backfill refuses to rewrite it. Each page commits independently,
   so retry with the same snapshot if a later page fails. After verifying the counts and
   reads through Ash, resume application and CDC writes.

## Migrate embedded maps

Graphs written by AshArcadic through 1.1 on ArcadeDB through 26.9 can
contain map properties stored as embedded documents. They still read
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
the update when changing their requirements. If the host uses Replicant directly
with the wal2json decoder, follow
[Replicant's decoder migration guide](https://github.com/baselabs/replicant/blob/baselabs_replicant-v2.0.0/docs/adr/0010-postgresql-server-support.md#wal2json-migration).
AshArcadic's pipeline uses pgoutput. Hosts using Arcadic's Bolt
transport directly should review [Arcadic's changelog](https://github.com/baselabs/arcadic/blob/main/CHANGELOG.md)
for its dependency and value-type changes.

If the application adds CDC to an existing non-CDC build, follow
[Add the optional dependency](../topics/replication/cdc.md#add-the-optional-dependency).

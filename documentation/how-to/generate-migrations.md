<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Generate and run ArcadeDB migrations

Use Ash's Mix tasks to generate, apply, adopt, and verify the ArcadeDB schema declared
by your resources. A stream groups shared resources by client and database. A resource
without a `database` uses the database returned by its client's admin connection. All
`:context` resources on a client share one tenant stream and one `tenant_database` rule.

## Generate and review a migration

Configure your application's `:ash_domains`, or pass `--domains MyApp.Graph`. From the application
root, run:

```sh
mix ash.codegen create_graph
mix ash.codegen --check
```

Commit the generated `.exs` migration and its `.json` snapshot together under
`priv/arcadic_migrations`. The filename carries the stream version. The migration header records
the SHA-256 of its snapshot and the previous snapshot.

Use `mix ash.codegen --dry-run` to preview changes without writing files. Use
`mix ash.codegen --dev` for a temporary migration. If you applied development migrations, roll
back to the last committed version while the development files are still present. Then run named
codegen to squash them into one migration per changed stream.

Codegen uses stored attribute sources, primary keys, identities, declared edges, and search indexes.
For edge properties, declare the storage type with the property name, for example
`properties role: :string`. The same-named action argument must store that type. Declare extra
indexes in the `custom_indexes` section. Set `migrate? false` on resources whose schema is managed
outside codegen.

A source or storage-type change requires `--allow-data-change` and an authored migration.
Review the generated population check and write both directions and the read-only reversal
preflight. ArcadeDB 26.11.1 permits one index per ordered property list. A generated replacement
needs a different name and field list. The migration creates and verifies the new index
before it drops the old one.

### Identity indexes

Generated identity indexes use the stored identity keys. For attribute tenancy, codegen also
includes the tenant discriminator unless the identity sets `all_tenants?: true`. For context
tenancy, the index enforces uniqueness within the tenant database.

With Ash's default `nils_distinct?: true`, a row with any nil identity key never conflicts.
ArcadeDB's `NULL_STRATEGY SKIP` skips a key only when every indexed field is null. Codegen
therefore accepts one nullable indexed field by itself and refuses a composite index with any
nullable field. A single declared key plus a tenant discriminator counts as composite.

Codegen names the identity it cannot enforce. This includes filtered identities, identities
with calculated or non-stored keys, `nils_distinct?: false` with nullable keys, and
`all_tenants?: true` with context tenancy. List such identities in `skip_unique_indexes`
inside the resource's `arcade` block to manage their uniqueness yourself.

For an existing generated index, follow
[Upgrade identity indexes](upgrading.md#identity-indexes).

### Upgrade primary-key indexes for attribute tenancy

If your latest snapshot indexes the tenant discriminator alongside the primary-key fields, run
named codegen to replace that index with the one described in
[Attribute tenancy](../topics/resources/multitenancy.md#attribute-tenancy).

```sh
mix ash.codegen enforce_primary_keys
mix ash.migrate
```

If migration reports `duplicate_index_keys`, use the reported type to find records that share
the same complete primary key. Resolve the collisions according to your application's data rules,
including any references to keys you change. Run `mix ash.migrate` again after resolving them.
The preflight reports schema type names and leaves the legacy index in place if it finds duplicates.
A rollback recreates and verifies the legacy index before it removes the primary-key-only index.

## Apply and reverse migrations

By default, tasks use `conn/1` with `%{tenant: nil, context: %{schema_admin: true}}`, or `conn/0` for
a fixed connection. Implement `admin_conns/1` when the normal route uses Bolt or needs a separate
SQL admin connection. Use HTTP or gRPC for schema SQL and HTTP for creating or dropping a
database. Configure routes to the same server with a common admin endpoint so the tasks can
identify duplicate physical databases. Each run resolves its entire inventory before executing DDL.

```sh
mix ash.setup
mix ash.migrate
mix ash.rollback --to 0
```

Implement `owned_databases?/0` and return `true` only for clients authorized to create and drop all
their target databases. For other clients, provision the database before setup.
`mix ash.tear_down` rolls back their managed schema to version zero and leaves the database in place.
Rollback and teardown check all selected databases before the first schema change. A reversal
that would drop a populated graph type fails this check. Dropping an owned database is refused
if any migration namespace has a positive baseline floor or an interrupted migration, or if a
resource with `migrate? false` routes to the database.

The corresponding namespaced tasks are `ash_arcadic.generate_migrations`, `ash_arcadic.create`,
`ash_arcadic.migrate`, `ash_arcadic.rollback`, and `ash_arcadic.drop`. Each accepts
`--migrations-path` to select a different history directory. Pass `--target NUMBER` to create,
migrate, roll back, or drop one numbered target. Generation covers every managed target.

### Context tenant databases

Implement `all_tenants/0` on each client serving context resources. Return the complete tenant
inventory as a list of strings, integers, or tenant structs. Each route uses
`%{tenant: tenant, context: %{schema_admin: true}}` with `conn/1` or `admin_conns/1` and resolves
the database through the same rule as Ash actions. Tenant database names must be distinct on
the same server and must differ from any shared database the fleet manages there.

Specify `ash.rollback --to VERSION` for a tenant fleet or multiple targets. The tasks report the
target and each database by position and exit unsuccessfully if any operation fails or has an
unknown outcome. Position follows sorted client and database targets, then inventory order
within each context target.

### Releases and new tenants

Ship the migration directory in the application's `priv`. Load the application configuration
and make its client dependencies available, then apply pending migrations from a release:

```elixir
AshArcadic.Schema.migrate_all(:my_app)
AshArcadic.Schema.provision_tenant({:my_app, MyApp.GraphClient}, "new_tenant")
```

Pass the client module alone when it belongs to the application that owns the history.
Provisioning checks the new tenant against the inventory and shared routes before it creates
an owned database or migrates an existing one. Add the tenant to the inventory for subsequent
fleet operations. Both functions return tagged results with per-database outcomes.

When another process holds the migration lease, both release functions retry the affected
database and read its migration history again after acquiring the lease. They retry for up to
60 seconds per database by default. Set `config :ash_arcadic, migration_lock_wait_ms: 120_000`
to change the wait in milliseconds, or set it to zero to fail immediately with
`:migration_locked`. Concurrent provisioners can reuse an owned database once the server
confirms it exists.

## Adopt and verify an existing schema

Generate an initial migration before adopting a manually managed database. Run the baseline
against the matching snapshot version as a client with permission to inspect the whole schema:

```sh
mix ash_arcadic.baseline --target 1 --version 1
mix ash_arcadic.verify --target 1
```

The baseline checks types, properties, and logical indexes under the migration lease. It
records the adopted versions and sets a rollback floor at the supplied version. For a fleet,
`--target` selects the stream and adoption checks every database in it. A single target can omit
the flag. A warning identifies types with cross-tenant duplicate primary keys without
printing any key or tenant values.

Confirm authored data steps independently, then pass `--assert-applied VERSION` for each
authored version in the adopted range. For settings ArcadeDB does not expose, inspect the
deployed index configuration and pass `--assert-setting 'INDEX_NAME:SETTING'` for each reported
reference, for example `--assert-setting 'Document[embedding]:similarity'`. Assertions apply
to every database selected by the command.

Run `verify` explicitly to check current schema against the latest snapshot. The command
reports missing, changed, and unexpected objects, plus settings it could not observe. It
ignores labels declared by resources with `migrate? false` that share the database.
Declare extra objects in a resource's `arcade` block to exclude them from drift reporting:

```elixir
external_objects ["AuditEntry", "Document.source_tag", "Document[source_tag]"]
```

A type exclusion covers its properties and indexes. Each property exclusion uses
`Type.property`, while an index uses its logical name as listed by ArcadeDB. Snapshot objects
are always checked.

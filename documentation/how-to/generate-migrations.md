<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Generate and run ArcadeDB migrations

Use Ash's Mix tasks to generate and apply schema for resources in shared ArcadeDB databases.
A migration stream groups resources by their client and declared database. A resource without a
`database` uses the database returned by its client's admin connection.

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
outside codegen. Use `skip_unique_indexes` for identities that ArcadeDB cannot enforce, such as
filtered identities or identities requiring nulls to compare equal.

A source or storage-type change requires `--allow-data-change` and an authored migration.
Review the generated population check and write both directions and the read-only reversal
preflight. ArcadeDB 26.11.1 permits one index per ordered property list. A generated replacement
needs a different name and field list so the new index can be created before the old one is removed.

## Apply and reverse migrations

By default, tasks use `conn/1` with `%{tenant: nil, context: %{schema_admin: true}}`, or `conn/0` for
a fixed connection. Implement `admin_conns/1` when the normal route uses Bolt or needs a separate
SQL admin connection. Use HTTP or gRPC. Configure clients that share a server with the same admin
endpoint so duplicate database targets can be detected.

```sh
mix ash.setup
mix ash.migrate
mix ash.rollback --to 0
```

Implement `owned_databases?/0` and return `true` only for clients authorized to create and drop all
their target databases. For other clients, provision the database before setup.
`mix ash.tear_down` rolls back their managed schema to version zero and leaves the database in place.
Generated reversals refuse to drop a populated graph type. Keep a separately provisioned database
for existing graphs until their migration history can be adopted explicitly.

The corresponding namespaced tasks are `ash_arcadic.generate_migrations`, `ash_arcadic.create`,
`ash_arcadic.migrate`, `ash_arcadic.rollback`, and `ash_arcadic.drop`. Each accepts
`--migrations-path` to select a different history directory.

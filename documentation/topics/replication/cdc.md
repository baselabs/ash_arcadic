<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# PostgreSQL change data capture

Use this guide when configuring an application that mirrors a PostgreSQL
publication into ArcadeDB through AshArcadic's Replicant sink. The
[tour](../../tutorials/tour.livemd#cdc-mirror) shows how the sink applies
decoded transactions to the graph.

## Add the optional dependency

Add `replicant` as a direct dependency in the application that uses the
sink. See [Compatibility](../about-ash-arcadic/compatibility.md) for the
supported range. If AshArcadic has already compiled without Replicant,
rebuild it after fetching the new dependency.

```console
mix deps.get
mix deps.clean ash_arcadic --build
mix compile
```

## Declare mirror resources

Add the `AshArcadic.Replicant` extension to a resource using
`AshArcadic.DataLayer`. In the `replicant` block, set `source_table`
and, when necessary, `source_schema`. All mirror resources and the
checkpoint must resolve to one ArcadeDB database. Use attribute tenancy
or a resource without multitenancy.

For a tenant-scoped mirror, set `tenant_attribute` to the source tenant
column. Configure that PostgreSQL table with `REPLICA IDENTITY FULL`.
The sink uses the old record to scope deletes and primary-key changes.
A tenant move with an unchanged primary key also needs the old tenant
so the sink can remove the stale copy.

List excluded source columns in `replicant`'s `skip`. Keep every
primary-key column in the projection and keep primary-key attributes
out of `arcade`'s `sensitive` list. An incoming column mapped to a
sensitive attribute halts the transaction unless it is skipped. Use
a graph-only field for data that the source does not supply.

Define primary create and destroy actions for the sink. Declare an
authorizer and deny ordinary writes to the mirror with Ash policies.
The compile-time verifier requires an authorizer. The application
enforces the write restriction through its policies.

## Start replication

Configure the source for logical replication, grant the connection role
replication access, and create the publication for the declared source
tables. Leave room for Replicant to create or resume its slot. See the
[Replicant docs](https://hexdocs.pm/replicant) for source setup.

Register each mirror in an Ash domain. Define a resource with
`AshArcadic.ReplicantCheckpoint` and give it a client that connects to
the mirrors' database. Define the sink with `AshArcadic.ReplicantSink`
using `domains:`, `checkpoint_resource:`, and `slot_name:`. Add
`AshArcadic.Replicant.Pipeline` to the application's supervision tree.
Supply a nonempty keyword list of Postgrex options as `connection:`.

```elixir
children = [
  {AshArcadic.Replicant.Pipeline,
   connection: source_connection_options,
   publication: "orders_pub",
   sink: MyApp.ReplicantSink}
]
```

An empty checkpoint starts a snapshot. A stored integer LSN resumes
from that checkpoint. A checkpoint read error stops startup. The
resolver rejects duplicate source mappings and the sink refuses to
apply with an empty index. Tables absent from a nonempty index are
skipped.

## Delivery and truncation

The sink commits mirror writes and the integer LSN in the same Ash
transaction. A transaction at or below the stored LSN is already
applied and is skipped on replay.

`on_truncate: :halt` (default) halts and rolls back a source transaction
that truncates a mirror table. Select `:mirror` only when deleting every
vertex of the mirror label in that database is intended. The delete
spans tenants.

See [Troubleshoot an operation](../../how-to/troubleshooting.md#cdc-sink)
for sink errors and [Telemetry events](../operations/telemetry.md#direct-events)
for delivery metrics.

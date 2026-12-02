<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Resources and connections

Use this guide to map an Ash resource to an ArcadeDB vertex type and supply the
connection the data layer uses for graph operations.

## Resource and property names

Set `data_layer: AshArcadic.DataLayer` and declare the client in the resource's
`arcade` block. The vertex label defaults to the resource module's short name.
Declare `label` explicitly when the resource maps to a different vertex type.

Use Ash attribute names in queries, actions, identities, relationships, and
index declarations. An attribute's `source:` option names its physical ArcadeDB
property. Create indexes and constraints over those physical names. Explicit
edge property names already refer to the physical schema. See
[Upgrade AshArcadic](../../how-to/upgrading.md#attribute-sources) when an
existing graph uses the old names.

## Connection routing

Implement `AshArcadic.Client` and set it with the `client` DSL option. The host
owns the connection options and database. A fixed client implements
`c:AshArcadic.Client.conn/0`. A routing client implements
`c:AshArcadic.Client.conn/1` and receives `%{tenant: tenant, context: context}`
with Ash's private context and top-level actor removed. When both callbacks
exist, the data layer calls `conn/1`.

For a resource without context tenancy, `database` in the `arcade` block
overrides the database supplied by the client. With context tenancy, the
data layer uses the [tenant database](multitenancy.md#context-tenancy).
Declare `c:AshArcadic.Client.transport/0` for clients whose routes all use
the same transport. See [locking reads](../queries/writes.md#locking-reads)
for the HTTP transport declaration.

For gRPC, connect with `Arcadic.Transport.Grpc` to a listener with the ArcadeDB
gRPC plugin enabled. The [compatibility table](../about-ash-arcadic/compatibility.md)
lists the codec dependency. See [Apply and reverse migrations](../../how-to/generate-migrations.md#apply-and-reverse-migrations)
for schema administration transports. The client configures authentication
and TLS.

## Stored values

The data layer dumps values through their declared Ash storage types before
encoding them. Binary values use standard base64, including binary leaves in
nested arrays. Maps use canonical JSON text with sorted keys, so equivalent
maps encode identically. Typed map fields use Ash's embedded representation.

Use a declared binary type or encode bytes explicitly when placing non-UTF-8
values into an untyped collection.

Reads load properties through their declared Ash type. The same applies to
mutation results, traversal IDs, and stored-field aggregate results. See
[backend errors](../../how-to/troubleshooting.md#backend-failures) for rejected
input and malformed stored properties.

## Query values and identifiers

The data layer binds query values as parameters. Labels, database names,
and property names appear in statement text only after identifier
validation. Use the same rules for any queries the host issues directly.

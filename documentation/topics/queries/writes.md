<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Writes and transactions

Use this guide to choose between individual writes, bulk actions, and
transactions when updating ArcadeDB through Ash.

## Upserts and atomic changes

An unconditional upsert uses Cypher `MERGE` on the primary key or declared
identity. Set `upsert_fields` for bulk upserts, which batch rows into one
statement. The create and match branches apply the respective atomic
changes. For concurrent creation of a new identity, enforce uniqueness in
the database or serialize writers. Sequential retries alone do not provide
a uniqueness constraint.

For shared databases, see [Attribute tenancy](../resources/multitenancy.md#attribute-tenancy)
for generated primary-key constraints and tenant-scoped upsert matching.

An `upsert_condition` guards updates to an existing row. A false condition
raises a stale-record error for a single write, or returns the old row if
`return_skipped_upsert?: true` is set. Bulk results omit skipped rows by
default. Conditional bulk upserts run per row.

Use atomic expression changes on supported stored fields. The data layer
rejects atomic writes to sensitive or skipped attributes and rejects changes
to the tenant discriminator. Binary and decimal references are unsupported
on the expression side.

## Bulk actions

Use `strategy: :atomic` for query-driven bulk updates or deletes when the
filter and changes can push down to one statement. A query matching zero
rows succeeds with an empty result. Bulk destroy can return the deleted
records' properties with `return_records?: true`.

Use `strategy: :stream` for a paged or combined query or an action with a
conditional after-batch hook. Use `Ash.update_many/4` for different
changes to individual records. The atomic path matches each primary key
and applies the shared action filter. Missing records are absent from
the result. Set the tenant on the bulk operation.

Separate autocommit bulk statements can run concurrently with
`transaction: false` and `max_concurrency`. Contended autocommit statements
retry on write conflicts below the action hooks. Configure total
client attempts with `config :ash_arcadic, :write_conflict_retries, 5`.
Use `1` to disable the client retry layer. Bulk sessions using
`transaction: :batch` can conflict at commit, where the statement retry
cannot help. Inspect the bulk result status and error count.

## Connection and session scope

Keep a transaction in its calling process. Its first write or locking
read opens the session. Same-route reads can see uncommitted writes.
Reads on another route use their own connections. A different database
or connection route rejects a write with `:cross_database_transaction`
or `:cross_route_transaction`. Propagate the error to roll back.

## Locking reads

Inside `Ash.transact/3`, `Ash.Query.lock(query, :for_update)` opens or
joins a repeatable-read HTTP session for a record query. Declare
`c:AshArcadic.Client.transport/0` returning `Arcadic.Transport.HTTP`
to advertise this capability. Combinations and ranked search do not
support the lock.

ArcadeDB checks page versions instead of taking a blocking record lock.
A concurrent change to another record on the same page can cause a conflict. Predicate and read-only
dependencies have no serializable guarantee. On
`AshArcadic.Errors.TransactionConflict`, retry the entire transaction,
including the reads that determined its writes.

See [Timeouts](../../how-to/troubleshooting.md#timeouts) for the bounds
that apply inside and outside a transaction.

<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Troubleshoot an operation

Use this guide when an AshArcadic operation fails, returns fewer records than
expected, or reaches a timeout. Start with the error class or symptom.

## Backend failures

`AshArcadic.Errors.BackendFailed` under `Ash.Error.Unknown` means ArcadeDB
cannot serve the action or a stored value cannot load through its Ash type.
Check the connection, database, and stored representation. An invalid caller
parameter or a uniqueness violation can appear under `Ash.Error.Invalid`.

When the reason is `invalid_params`, check whether the input includes a
non-UTF-8 binary inside an untyped collection. Use a declared binary type or
encode the bytes explicitly. The error omits the rejected values. See
[Stored values](../topics/resources/resources.md#stored-values).

An `already_exists` reason means ArcadeDB reported a taken name or an ambiguous
conflict. Check the operation and its target. Confirmed unique-index violations
return `duplicate_key` and appear as `Ash.Error.Changes.InvalidChanges` on writes
and at transaction commit.

An `outcome_unknown` reason means a dispatched operation may already have taken
effect. Read back the affected state before retrying. AshArcadic does not replay
the write or commit. Schema tasks report `schema_outcome_unknown` when a
transport error leaves a schema operation unconfirmed.

## Tenants, reads, and writes

| Symptom | What to check |
| --- | --- |
| `Ash.Error.Invalid.TenantRequired` | Pass a nonblank tenant for the action. For context tenancy, confirm that the resolver returns the correct database. |
| `Ash.Error.Query.UnsortableField` | Choose an orderable stored attribute. [Filter and sort](../topics/queries/reads.md#filter-and-sort) lists the supported shapes. |
| `AshArcadic.Errors.UnsupportedFilter` | Check for skipped or sensitive attributes, aggregates, and unsupported expressions. |
| A related field is reported as not filterable | Use an authorized read on the destination. See [Property relationships](../topics/resources/relationships.md#property-relationships). |
| A second keyset page fails | Check that the actor can read each sort field and that the cursor came from the same ordered query. |
| `StaleRecord` on a single-row mutation | Check the tenant and action filter, and whether the row still exists. For conditional upserts, see [Upserts and atomic changes](../topics/queries/writes.md#upserts-and-atomic-changes). |
| An upsert returns no row | A delete may have raced the write. Check whether the identity still exists before retrying. |
| `ConcurrentModificationException` or duplicate upserts | Check [bulk retry and uniqueness requirements](../topics/queries/writes.md#bulk-actions). See [Tune storage and indexing](performance.md) for bucket and index placement. |
| Maps read correctly but equality filters miss older rows | Follow [Migrate embedded maps](upgrading.md#migrate-embedded-maps). |

## Ranked search

For missing full-text indexes, compare the physical index's ordered property
list with the declaration and check the tenant database. If index creation
fails on an implicitly created property, declare the property as `STRING`
before creating the index.

When a sparse search misses older records or the candidate set exceeds its
limit, see [Ranked search](../topics/queries/ranked-search.md).
The limit failure uses `AshArcadic.Errors.QueryFailed`.

## Transactions

For `AshArcadic.Errors.TransactionConflict`, retry the whole transaction.
For `:cross_database_transaction` and `:cross_route_transaction`, check
that all writes use the same connection route. Work in a spawned task
does not see the original session. See [Connection and session scope](../topics/queries/writes.md#connection-and-session-scope).

A `:transaction_begin_failed` reason calls for checking the connection
and database. A `:transaction_commit_failed` reason may indicate a lost
response. Check whether the changes took effect before retrying.

## CDC sink

| Error or symptom | What to check |
| --- | --- |
| `:tenant_required` | Verify `REPLICA IDENTITY FULL` on the tenant-scoped source table and confirm the configured source tenant column is present. |
| `:empty_index` | Register the mirror in a domain listed in the sink's `domains:` option. |
| `:sensitive_plaintext` | Add the arriving source column to the mirror's `skip` list. |
| `:checkpoint_read_fault` | Check ArcadeDB availability and the checkpoint client's database. Retry startup after the checkpoint becomes readable. |
| `:truncate_halt` | Check the source transaction. The [CDC guide](../topics/replication/cdc.md#delivery-and-truncation) describes the available truncate policies. |
| A CDC module is undefined after adding Replicant | [Rebuild the data layer with Replicant present](../topics/replication/cdc.md#add-the-optional-dependency). |

## Timeouts

An explicit HTTP command timeout bounds both the per-chunk receive
wait and the whole response for each attempt. Resolve the effective
timeout in this order.

1. Use the read action's `timeout`, a `data_layer` context timeout,
   or the write changeset's timeout as applicable. The changeset timeout
   also applies to query-scoped bulk updates and deletes.
2. Use `timeout` in the resource's `arcade` block.
3. Use `timeout:` on `Arcadic.connect/3`. With no configured value,
   the HTTP client uses its 15-second per-chunk default.

Manual traversal loads use the resource or connection timeout.
Within a transaction, the opening connection keeps its timeout unless
a call supplies a more specific one. Later resources do not rebuild
the connection default.

`Ash.Query.timeout/2` and read call-site `timeout:` only bound the
whole action outside a transaction. A bulk create call-site timeout
also bounds the action and defaults to `:infinity`. The in-flight
request can continue up to its HTTP timeout after an Ash deadline.

Failover and conflict retries each get their own attempt budget.
A timed-out write is not retried because ArcadeDB may already have
applied it. The data layer does not enforce the transaction body's
`timeout` option. Set explicit operation timeouts for session calls.

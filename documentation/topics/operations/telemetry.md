<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Telemetry events

Use this reference to subscribe to AshArcadic operations and CDC events.
Operation metadata describes the shape of work without carrying row
values or tenant identifiers.

## Span events

The emitter uses `:telemetry.span/3` with `[:ash_arcadic, operation]` as
the prefix. Start events carry `:system_time` and `:monotonic_time` measurements.
Stop and exception events carry `:duration` and `:monotonic_time`.
Telemetry adds exception metadata such as `:kind`, `:reason`, and `:stacktrace`.

| Event name (`[:ash_arcadic, …]`) | Operation |
|---|---|
| `:read` | Flat reads, reads that fold aggregates, and combination branch reads |
| `:aggregate` | query aggregates (`count/sum/avg/min/max/first/list/exists`) |
| `:create` | single-record create |
| `:bulk_create` | `bulk_create/3` (incl. multi-row bulk upsert) |
| `:upsert` | single-row `MERGE` upsert (incl. `upsert_condition` flow) |
| `:update` | single-record update (atomics fold in) |
| `:update_query` | query-scoped bulk update push-down (one statement) |
| `:update_many` | heterogeneous per-record bulk update |
| `:destroy` | single-record destroy |
| `:destroy_query` | query-scoped bulk destroy push-down |
| `:transaction` | `transaction/4` body |
| `:stored_value_backfill` | `AshArcadic.StoredValueBackfill.run/3` (including dry runs) |
| `:create_edge` | `AshArcadic.Changes.CreateEdge` |
| `:destroy_edge` | `AshArcadic.Changes.DestroyEdge` |
| `:traverse` | `AshArcadic.ManualRelationships.Traverse` relationship load |

## Direct events

| Event | Measurements | Metadata |
|---|---|---|
| `[:ash_arcadic, :vector, :candidate_count]` | `count` (tenant-scoped candidate `@rid`s materialized for `:attribute` vector search) | `%{}` |
| `[:ash_arcadic, :replicant, :transaction, :apply]` | `change_count`, `duration` | `slot`, `commit_lsn` |
| `[:ash_arcadic, :replicant, :transaction, :skip]` | `duration` (replay-gate hit) | `slot`, `commit_lsn` |

## Metadata allowlist

Span metadata uses the following keys. The emitter checks keys before
passing the metadata to telemetry handlers.

`resource` · `multitenancy` · `tenant?` · `internal?` · `stale?` ·
`in_transaction?` · `properties?` · `direction` · `row_count` · `batch_size` ·
`group_count` · `matched` · `destination_count` · `depth` · `result` ·
`kinds` · `aggregate_count` · `calculation_count` · `distinct?` ·
`combination?` · `combination_types` · `combination_strategy` ·
`traversal_aggregate?` · `aggregate_kinds` · `bulk_upsert?` · `vector_search?` ·
`vector_kind`

## Attach a handler

```elixir
:telemetry.attach(
  "my-app-ash-arcadic-read",
  [:ash_arcadic, :read, :stop],
  fn _event, measurements, metadata, _config ->
    :telemetry.execute(
      [:my_app, :db, :read],
      %{duration: measurements.duration},
      %{resource: metadata.resource}
    )
  end,
  nil
)
```

<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Telemetry events

Use this reference to instrument an application that runs AshArcadic
operations or mirrors PostgreSQL changes. Event metadata contains
operation details without row values or tenant identifiers.

## Span events

The emitter uses `:telemetry.span/3` with `[:ash_arcadic, operation]` as
the prefix. Start events carry `:system_time` and `:monotonic_time` measurements.
Stop and exception events carry `:duration` and `:monotonic_time`.
Telemetry adds exception metadata such as `:kind`, `:reason`, and `:stacktrace`.

| Operation segment | Operation |
|---|---|
| `:read` | Record reads, including inline aggregates, combinations, and ranked search |
| `:aggregate` | Query aggregates |
| `:create` | Single-record create |
| `:bulk_create` | Bulk create, including multi-row upserts |
| `:upsert` | Single-record upsert, including conditional upserts |
| `:update` | Single-record update |
| `:update_query` | Query-scoped bulk update |
| `:update_many` | Bulk update with per-record changes |
| `:destroy` | Single-record destroy |
| `:destroy_query` | Query-scoped bulk destroy |
| `:transaction` | Transaction body |
| `:stored_value_backfill` | `AshArcadic.StoredValueBackfill.run/3` (including dry runs) |
| `:create_edge` | `AshArcadic.Changes.CreateEdge` |
| `:destroy_edge` | `AshArcadic.Changes.DestroyEdge` |
| `:traverse` | `AshArcadic.ManualRelationships.Traverse` relationship load |

## Direct events

| Event | Measurements | Metadata |
|---|---|---|
| `[:ash_arcadic, :vector, :candidate_count]` | `count` (record IDs selected for scoped ranked search) | `%{}` |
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
`traversal_aggregate?` · `aggregate_kinds` · `bulk_upsert?` · `vector_search?` · `vector_kind`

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

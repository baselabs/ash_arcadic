# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

# Compile-gated on the optional `replicant` dep (see AshArcadic.Replicant.Apply): this module
# delegates to the gated `Apply` and carries `Replicant.Change`/`Replicant.lsn` typespecs, so it
# compiles only when `replicant` is present. Keep the guard.
if Code.ensure_loaded?(Replicant.Sink) do
  defmodule AshArcadic.Replicant.Sink.Impl do
    @moduledoc false

    # Replicant delivers snapshot batches before streaming changes for the slot.
    # The first batch for each table clears that mirror, so restarting a
    # partial snapshot begins from an empty projection. Apply later batches
    # without clearing again. Record the snapshot watermark only after every
    # table completes. A failed batch must leave snapshot replay possible.

    alias AshArcadic.Replicant.Apply
    alias AshArcadic.Replicant.Resolver

    @doc "Build the Apply config, refreshing the resolver index at pipeline startup."
    @spec config(module(), :cached | :refresh) :: Apply.config()
    def config(sink, mode \\ :cached) do
      %{domains: domains, checkpoint: checkpoint, slot: slot} =
        sink.__ash_arcadic_replicant_config__()

      key = {__MODULE__, sink}
      cached = if mode == :cached, do: :persistent_term.get(key, nil)

      case cached || build_index(key, domains) do
        {:ok, index} ->
          %{resolver_index: index, checkpoint: checkpoint, slot: slot, authorize?: false}

        {:error, _reason} ->
          raise ArgumentError,
                "ash_arcadic replicant: resolver index build failed (a duplicate or missing " <>
                  "source_table in the sink's domains) — the sink must not start"
      end
    end

    defp build_index(key, domains) do
      result = Resolver.build_index(domains)
      :persistent_term.put(key, result)
      result
    end

    @doc """
    Persist one snapshot batch for `context.table`, upserting each row by PK (Ch3). On
    `context.first_for_table?` the table's prior mirror rows are cleared first, atomic with
    the batch (see the moduledoc for the blanket-clear-with-convergence semantics). An
    unmapped table is a legitimate partial-publication skip (`:ok`). Does NOT advance the
    checkpoint. Returns `:ok` or a value-free `{:error, _}`.
    """
    @spec handle_snapshot(Apply.config(), [Replicant.Change.t()], map()) :: :ok | {:error, term()}
    def handle_snapshot(config, changes, %{table: qualified, first_for_table?: first?}) do
      # Fail closed on a WHOLESALE-empty index BEFORE any write (never "complete" an empty
      # mirror); a NON-empty index with an unmapped table stays a partial-publication skip.
      # The rescue/catch mirrors `apply_transaction/2`'s boundary: this pre-batch body (index
      # guard, table parse, lookup) runs OUTSIDE `run_snapshot_batch`'s own rescue, so a raise
      # here (e.g. a malformed non-binary `context.table`) also routes value-free — symmetric
      # fail-closed, never a raw uncaught error.
      with :ok <- Apply.reject_empty_index(config) do
        {schema, table} = split_qualified(qualified)

        case Resolver.lookup(config.resolver_index, schema, table) do
          nil -> :ok
          resource -> run_snapshot_batch(config, resource, changes, first?)
        end
      end
    rescue
      exception -> {:error, Apply.boundary_error(exception)}
    catch
      kind, value when kind in [:throw, :exit] -> {:error, Apply.boundary_error(value)}
    end

    # ONE session (Ch1): the first_for_table? clear + every row upsert commit atomically, so
    # a redo never observes a half-cleared / half-loaded table. `[resource]` is non-empty, so
    # `Ash.transaction/2` engages the data-layer session. Route every failure — returned
    # rollback, raise, or throw/exit — through the value-free boundary.
    defp run_snapshot_batch(config, resource, changes, first?) do
      case Ash.transaction([resource], fn ->
             apply_snapshot_batch(config, resource, changes, first?)
           end) do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, Apply.boundary_error(reason)}
      end
    rescue
      exception -> {:error, Apply.boundary_error(exception)}
    catch
      kind, value when kind in [:throw, :exit] -> {:error, Apply.boundary_error(value)}
    end

    # The batch body, inside the enclosing snapshot session: clear the table on the first
    # batch (redo-safety), then upsert each row via the reused live-stream :insert path. The
    # tenant-blind label clear is the SHARED `Apply.clear_label!/2` (the same mechanism as the
    # truncate `:mirror` path), tagged `:snapshot`.
    defp apply_snapshot_batch(config, resource, changes, first?) do
      if first?, do: Apply.clear_label!(resource, :snapshot)
      Enum.each(changes, fn change -> Apply.apply_change(config, snapshot_insert(change)) end)
    end

    @doc """
    The snapshot handoff commit (Ch3): durably set `checkpoint := snapshot_lsn` and return
    it. Until this succeeds the checkpoint stays `nil`, so a crash before it re-runs the
    whole snapshot. Returns `{:ok, snapshot_lsn}` or a value-free `{:error, _}`.
    """
    @spec handle_snapshot_complete(Apply.config(), Replicant.lsn()) ::
            {:ok, Replicant.lsn()} | {:error, term()}
    def handle_snapshot_complete(config, snapshot_lsn) do
      # Fail closed on a WHOLESALE-empty index BEFORE the write (never advance the checkpoint
      # to "complete" a snapshot that mirrored nothing — that would lock in invisible loss).
      with :ok <- Apply.reject_empty_index(config),
           {:ok, effective_lsn} <-
             Ash.transaction([config.checkpoint], fn ->
               advance_snapshot_checkpoint(config, snapshot_lsn)
             end) do
        {:ok, effective_lsn}
      else
        {:error, reason} -> {:error, Apply.boundary_error(reason)}
      end
    rescue
      exception -> {:error, Apply.boundary_error(exception)}
    catch
      kind, value when kind in [:throw, :exit] -> {:error, Apply.boundary_error(value)}
    end

    @doc false
    # Monotonic by CONSTRUCTION inside the snapshot transaction (the same discipline as the
    # apply path's replay gate): a snapshot LSN at or below the stored watermark is a NO-OP,
    # never a regression of the durable checkpoint (review catch 2026-10-16 — the apply
    # path's is_integer guard made the watermark monotonic there; this was the one
    # unguarded writer of the same field). Returns the EFFECTIVE durable watermark (the
    # stored one on a no-op), so the acknowledgment never reports an LSN the checkpoint
    # does not hold.
    defp advance_snapshot_checkpoint(config, snapshot_lsn) do
      stored = config.checkpoint.for_slot(config.slot)

      if snapshot_advance?(stored, snapshot_lsn) do
        config.checkpoint.upsert_lsn(config.slot, snapshot_lsn)
        snapshot_lsn
      else
        stored
      end
    end

    @doc false
    # A nil/absent stored watermark (first snapshot), a CORRUPT non-integer stored value
    # (self-heal by overwriting — matching the apply path's replay-gate posture), or a
    # strictly-greater snapshot LSN advances; an equal or older integer LSN never regresses
    # the durable checkpoint.
    def snapshot_advance?(stored, snapshot_lsn)
        when (not is_integer(stored) or stored < snapshot_lsn) and is_integer(snapshot_lsn),
        do: true

    def snapshot_advance?(_stored, _snapshot_lsn), do: false

    # A snapshot row arrives as %Change{op: :snapshot}; the apply invariant map upserts on
    # :insert (MERGE by PK). Rewrite the op via a MAP update so the whole T5 upsert path
    # (attrs_for_upsert / resolve_tenant! / empty-identity + sensitive guards) is reused
    # byte-identically. `Apply.apply_change/2` raises value-free on any failure, rolling the
    # batch back.
    defp snapshot_insert(change), do: %{change | op: :insert}

    # `context.table` is `"schema.table"` or a bare `"table"`; apply the SAME nil-schema →
    # "public" default `Resolver.lookup/3` / the index keys use.
    defp split_qualified(qualified) do
      case String.split(qualified, ".", parts: 2) do
        [schema, table] -> {schema, table}
        [table] -> {"public", table}
      end
    end
  end
end

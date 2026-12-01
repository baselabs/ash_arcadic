# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

# Compile-gated on the optional `replicant` dep (see AshArcadic.Replicant.Apply): this module
# calls `Replicant.start_link/1` and the gated `Impl`, so it compiles only when `replicant` is
# present. Keep the guard.
if Code.ensure_loaded?(Replicant.Sink) do
  defmodule AshArcadic.Replicant.Pipeline do
    @moduledoc """
    Starts a supervised Replicant pipeline for an `AshArcadic.ReplicantSink`.

        children = [
          {AshArcadic.Replicant.Pipeline,
           connection: source_connection_options,
           publication: "orders_pub",
           sink: MyApp.ReplicantSink}
        ]

    An empty checkpoint starts a snapshot. A stored checkpoint resumes
    replication. A checkpoint read failure stops startup. Replicant owns
    the running pipeline, so the startup child uses `restart: :temporary`.
    """

    alias AshArcadic.Replicant.Error
    alias AshArcadic.Replicant.Sink.Impl

    @doc """
    Returns a temporary supervision child spec keyed by the sink slot.

    Supply `:connection`, `:publication`, and the `:sink` module.
    """
    @spec child_spec(keyword()) :: Supervisor.child_spec()
    def child_spec(opts) do
      sink = Keyword.fetch!(opts, :sink)
      %{slot: slot} = sink.__ash_arcadic_replicant_config__()

      %{
        id: {__MODULE__, slot},
        start: {__MODULE__, :start_link, [opts]},
        type: :supervisor,
        restart: :temporary
      }
    end

    @doc """
    Starts replication after validating the sink's source mappings.

    Returns the result of `Replicant.start_link/1`.
    """
    @spec start_link(keyword()) :: {:ok, pid()} | {:error, term()}
    def start_link(opts) do
      sink = Keyword.fetch!(opts, :sink)
      connection = Keyword.fetch!(opts, :connection)
      publication = Keyword.fetch!(opts, :publication)
      %{slot: slot} = Impl.config(sink, :refresh)

      Replicant.start_link(
        [connection: connection, slot_name: slot, publication: publication, sink: sink] ++
          start_mode(sink)
      )
    end

    @doc """
    Selects snapshot or resume from the sink's checkpoint.

    Raises `AshArcadic.Replicant.Error` with reason `:checkpoint_read_fault`
    if the checkpoint cannot be read.
    """
    @spec start_mode(module()) :: [snapshot: boolean()]
    def start_mode(sink) do
      case safe_checkpoint(sink) do
        {:ok, nil} -> [snapshot: true]
        {:ok, _watermark} -> [snapshot: false]
        # A read fault (or any non-`{:ok, _}` result) means the checkpoint state is UNKNOWN — no
        # start-mode can be chosen safely, so fail closed rather than silently forward-only.
        _fault -> raise Error.exception(reason: :checkpoint_read_fault)
      end
    end

    # Isolate a checkpoint READ fault (a raise/throw/exit while reading the durable watermark) as
    # a `:read_fault` sentinel that is NOT `{:ok, _}`, value-free — the reason is never inspected.
    # `start_mode/1` turns it into a fail-closed halt: on an actually-empty checkpoint a
    # forward-only resume would skip the snapshot bootstrap and permanently omit every pre-slot
    # row, so an unknown checkpoint state must halt the start (a transient fault → operator retry),
    # never default to resume.
    defp safe_checkpoint(sink) do
      sink.checkpoint()
    rescue
      _ -> :read_fault
    catch
      _kind, _reason -> :read_fault
    end
  end
end

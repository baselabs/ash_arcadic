# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.ReplicantSink do
  @moduledoc """
  Generates a `Replicant.Sink` that mirrors PostgreSQL changes into ArcadeDB.

      use AshArcadic.ReplicantSink,
        domains: [MyApp.Graph],
        checkpoint_resource: MyApp.Checkpoint,
        slot_name: "graph_mirror"

  Add Replicant as a direct application dependency before using the macro.
  The sink resolves mirrors from the declared domains. The checkpoint must
  use the same ArcadeDB database as the mirror resources.
  """

  # Aliased at the macro-module level so the SHORT names resolve inside the `quote`
  # (Elixir expands aliases using this module's alias table, so the generated consumer
  # code is correctly fully-qualified without the consumer needing its own alias).
  alias AshArcadic.Replicant.Apply
  alias AshArcadic.Replicant.Sink.Impl

  @options Spark.Options.new!(
             domains: [type: {:list, :module}, required: true],
             checkpoint_resource: [type: :module, required: true],
             slot_name: [type: :string, required: true]
           )

  @doc false
  def validate_options!(opts) do
    with true <- Keyword.keyword?(opts),
         {:ok, opts} <- Spark.Options.validate(opts, @options) do
      opts
    else
      _ ->
        raise ArgumentError,
              "invalid ReplicantSink options (expected domains, checkpoint_resource, slot_name)"
    end
  end

  @doc false
  defmacro __using__(opts) do
    quote do
      @behaviour Replicant.Sink

      sink_options = AshArcadic.ReplicantSink.validate_options!(unquote(opts))

      @ash_arcadic_replicant_config %{
        domains: sink_options[:domains],
        checkpoint: sink_options[:checkpoint_resource],
        slot: sink_options[:slot_name]
      }

      @doc false
      def __ash_arcadic_replicant_config__, do: @ash_arcadic_replicant_config

      defp __config__, do: Impl.config(__MODULE__)

      @impl Replicant.Sink
      def checkpoint do
        %{checkpoint: checkpoint, slot: slot} = @ash_arcadic_replicant_config
        {:ok, checkpoint.for_slot(slot)}
      end

      @impl Replicant.Sink
      def handle_transaction(txn), do: Apply.apply_transaction(__config__(), txn)

      @impl Replicant.Sink
      def sink_kind, do: :state_mirror

      @impl Replicant.Sink
      def handle_snapshot(changes, context),
        do: Impl.handle_snapshot(__config__(), changes, context)

      @impl Replicant.Sink
      def handle_snapshot_complete(snapshot_lsn),
        do: Impl.handle_snapshot_complete(__config__(), snapshot_lsn)

      defoverridable checkpoint: 0,
                     handle_transaction: 1,
                     sink_kind: 0,
                     handle_snapshot: 2,
                     handle_snapshot_complete: 1
    end
  end
end

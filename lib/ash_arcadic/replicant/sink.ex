# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.ReplicantSink do
  @moduledoc """
  `use AshArcadic.ReplicantSink, domains: [...], checkpoint_resource: MyGraph.Checkpoint,
  slot_name: "sirtify_graph"` generates a `Replicant.Sink` implementation bound to a
  host's config — the Postgres→ArcadeDB effect-once CDC mirror's delivery seam.

  The generated module implements (`../replicant/lib/replicant/sink.ex` — the behaviour):

    * `checkpoint/0` → `{:ok, checkpoint_resource.for_slot(slot_name)}` — the durable
      integer watermark, or `nil` (never applied). Reads the baked checkpoint resource
      directly (no resolver index), so it is cheap and safe to call at pipeline start
      for the Ch3 start-mode decision.
    * `handle_transaction/1` → delegates to `AshArcadic.Replicant.Apply.apply_transaction/2`
      (the effect-once core: one `Ash.transaction` co-committing the mirrored writes and
      the watermark advance).
    * `sink_kind/0` → `:state_mirror`. The graph is a rebuildable projection; this gates
      `Replicant.Config`'s go-forward start guard (an empty-checkpoint `:state_mirror`
      is refused without `go_forward_only: true` OR a snapshot — see the Pipeline).
    * `handle_snapshot/2` + `handle_snapshot_complete/1` → the Ch3 bootstrap (both
      required, so `Replicant.Sink.supports_snapshot?/1` is true and `snapshot: true` is
      accepted; a partial impl is rejected `:snapshot_unsupported`). Delegated to
      `AshArcadic.Replicant.Sink.Impl` — see there for the `first_for_table?`
      redo-safety semantics.

  ## Config (`__config__/0`)

  The `Replicant.Sink` callbacks carry no pipeline context, so the config is baked into
  the generated module: `domains`, `checkpoint_resource`, `slot_name`. The
  `AshArcadic.Replicant.Apply.config` map (`resolver_index` + `checkpoint` + `slot` +
  `authorize?: false`) is assembled by `AshArcadic.Replicant.Sink.Impl.config/1`, which
  uses the resolver index compiled into that sink module. A duplicate or missing
  `source_table` fails closed at pipeline start.

  ## `optional: true` compile note

  `replicant` is an `optional: true` dep. `AshArcadic.Replicant.Apply` / `Sink.Impl` /
  `Pipeline` reference `%Replicant.Transaction{}` / `%Replicant.Change{}` structs and
  `Replicant.start_link/1` (hard compile-time dependencies), so those three modules are
  **compile-gated** on `if Code.ensure_loaded?(Replicant.Sink)` — a non-CDC host builds
  ash_arcadic without `replicant` and that subtree simply compiles away. A host that uses
  the CDC sink adds `{:replicant, ">= 1.6.0 and < 3.0.0-0"}` to its own deps;
  `use AshArcadic.ReplicantSink`
  requires it (its `@behaviour Replicant.Sink` / delegation to `Apply` bind at the host's
  compile). If a host adds `replicant` AFTER an initial non-CDC compile, run
  `mix deps.get && mix deps.clean ash_arcadic --build && mix compile` so the gated subtree
  recompiles with `replicant` present (`mix deps.compile ash_arcadic --force` alone can rebuild ash_arcadic
  before `replicant` is compiled, leaving the gate false).
  """

  # Aliased at the macro-module level so the SHORT names resolve inside the `quote`
  # (Elixir expands aliases using this module's alias table, so the generated consumer
  # code is correctly fully-qualified without the consumer needing its own alias).
  alias AshArcadic.Replicant.Apply
  alias AshArcadic.Replicant.Resolver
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
        resolver: Resolver.compile_index(sink_options[:domains]),
        checkpoint: sink_options[:checkpoint_resource],
        slot: sink_options[:slot_name]
      }

      @doc false
      def __ash_arcadic_replicant_config__, do: @ash_arcadic_replicant_config

      # Reject an invalid compiled index before using the configuration.
      defp __config__, do: Impl.config(__ash_arcadic_replicant_config__())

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

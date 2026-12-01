# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant.Verifiers.ValidatePrimaryKeyNotSkipped do
  @moduledoc false
  use Spark.Dsl.Verifier
  alias Spark.Dsl.Transformer
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    skip = Verifier.get_option(dsl_state, [:replicant], :skip, [])

    offending =
      dsl_state
      |> Verifier.get_entities([:attributes])
      |> Enum.find(&(&1.primary_key? and &1.name in skip))

    case offending do
      nil ->
        :ok

      attr ->
        {:error,
         DslError.exception(
           module: Verifier.get_persisted(dsl_state, :module),
           path: [:replicant, :skip],
           location: Transformer.get_opt_anno(dsl_state, [:replicant], :skip),
           message:
             "the primary-key attribute #{inspect(attr.name)} of a `replicant` mirror " <>
               "must not be in the replicant `skip` list: `attrs_for_upsert/2` drops every " <>
               "skipped column from the write inputs, so the sink would upsert WITHOUT the " <>
               "identity — a UUID key gets a fresh random value each apply (duplicate " <>
               "vertices; deletes can never match). Remove #{inspect(attr.name)} from `skip` " <>
               "(a mirror identity must be written to be matchable)."
         )}
    end
  end
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateSearchIndexNames do
  @moduledoc false
  use Spark.Dsl.Verifier

  alias AshArcadic.{FullTextIndex, SparseVectorIndex, VectorIndex}
  alias Spark.Dsl.Entity
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @index_types [VectorIndex, SparseVectorIndex, FullTextIndex]

  @impl true
  def verify(dsl_state) do
    dsl_state
    |> Verifier.get_entities([:arcade])
    |> Enum.filter(&(&1.__struct__ in @index_types))
    |> Enum.reduce_while(%{}, &check_name(&1, &2, dsl_state))
    |> case do
      {:error, _} = error -> error
      %{} -> :ok
    end
  end

  defp check_name(%kind{name: name} = index, seen, dsl_state) do
    case seen do
      %{^name => previous} when previous != kind ->
        {:halt,
         {:error,
          DslError.exception(
            module: Verifier.get_persisted(dsl_state, :module),
            path: [:arcade, name],
            location: Entity.anno(index),
            message: "search index names must be unique across all kinds"
          )}}

      _ ->
        {:cont, Map.put(seen, name, kind)}
    end
  end
end

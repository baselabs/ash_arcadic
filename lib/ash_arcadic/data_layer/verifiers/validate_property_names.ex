# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidatePropertyNames do
  @moduledoc false
  use Spark.Dsl.Verifier

  alias AshArcadic.DataLayer.Info
  alias Spark.Dsl.Entity
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    skip = Info.skip(dsl_state)

    dsl_state
    |> Ash.Resource.Info.attributes()
    |> Enum.reject(&(&1.name in skip))
    |> Enum.reduce_while(MapSet.new(), &validate(&1, &2, dsl_state))
    |> case do
      {:error, _} = error -> error
      %MapSet{} -> :ok
    end
  end

  defp validate(attribute, seen, dsl_state) do
    property = Info.property_name(attribute)

    cond do
      not Arcadic.Identifier.valid?(property) ->
        invalid(dsl_state, attribute, "must resolve to a valid ArcadeDB property name")

      MapSet.member?(seen, property) ->
        invalid(dsl_state, attribute, "must resolve to a unique ArcadeDB property name")

      true ->
        {:cont, MapSet.put(seen, property)}
    end
  end

  defp invalid(dsl_state, attribute, message) do
    {:halt,
     {:error,
      DslError.exception(
        module: Verifier.get_persisted(dsl_state, :module),
        path: [:attributes, attribute.name, :source],
        location: Entity.property_anno(attribute, :source) || Entity.anno(attribute),
        message: message
      )}}
  end
end

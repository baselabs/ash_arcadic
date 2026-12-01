# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateRelationshipFk do
  @moduledoc false

  # This verifier can inspect only join attributes owned by the resource being
  # compiled. A destination foreign key is normally checked by its inverse
  # belongs_to declaration. The filter compiler also rejects sensitive joins
  # when a relationship points at a resource without that inverse.

  use Spark.Dsl.Verifier
  alias Spark.Dsl.Entity
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    case Verifier.get_option(dsl_state, [:arcade], :sensitive, []) do
      [] -> :ok
      sensitive -> do_verify(dsl_state, MapSet.new(sensitive))
    end
  end

  defp do_verify(dsl_state, sensitive) do
    module = Verifier.get_persisted(dsl_state, :module)
    local = dsl_state |> Verifier.get_entities([:attributes]) |> MapSet.new(& &1.name)

    dsl_state
    |> Verifier.get_entities([:relationships])
    |> Enum.reduce_while(:ok, fn rel, :ok ->
      case offending_join_attr(rel, sensitive, local) do
        nil -> {:cont, :ok}
        attr -> {:halt, reject(module, rel, attr)}
      end
    end)
  end

  # Join attributes that live ON this resource (present in `local`) AND are declared `sensitive`.
  defp offending_join_attr(rel, sensitive, local) do
    [
      Map.get(rel, :source_attribute),
      Map.get(rel, :destination_attribute),
      Map.get(rel, :source_attribute_on_join_resource),
      Map.get(rel, :destination_attribute_on_join_resource)
    ]
    |> Enum.find(fn a ->
      not is_nil(a) and MapSet.member?(local, a) and MapSet.member?(sensitive, a)
    end)
  end

  defp reject(module, relationship, attr) do
    {:error,
     DslError.exception(
       module: module,
       path: [:relationships, relationship.name],
       location: Entity.anno(relationship),
       message:
         "relationship #{inspect(relationship.name)} joins on attribute #{inspect(attr)}, which is " <>
           "`sensitive` (app-side-encrypted binary). An encrypted FK cannot be IN-joined and " <>
           "silently breaks relationship loading; a join key must be plaintext. Remove it from " <>
           "`sensitive`, or use a non-sensitive join attribute."
     )}
  end
end

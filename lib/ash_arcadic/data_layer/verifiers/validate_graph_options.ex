# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateGraphOptions do
  @moduledoc false
  use Spark.Dsl.Verifier

  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.Changes.{CreateEdge, DestroyEdge}
  alias AshArcadic.DataLayer.Info
  alias AshArcadic.ManualRelationships.Traverse
  alias Spark.Dsl.Entity
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    module = Verifier.get_persisted(dsl_state, :module)
    edges = dsl_state |> Info.edges() |> MapSet.new(& &1.name)

    Enum.find_value(ResourceInfo.relationships(dsl_state), :ok, &check_relationship(&1, module))
    |> case do
      :ok ->
        Enum.find_value(ResourceInfo.actions(dsl_state), :ok, fn action ->
          dsl_state
          |> ResourceInfo.action_changes(action)
          |> Enum.find_value(&check_change(&1, action, edges, module))
        end)

      error ->
        error
    end
  end

  defp check_relationship(%{manual: {Traverse, opts}} = relationship, module) do
    case Traverse.validate_relationship_opts(opts, relationship.cardinality) do
      :ok ->
        nil

      {:error, message} ->
        error(
          module,
          [:relationships, relationship.name, :manual],
          Entity.property_anno(relationship, :manual) || Entity.anno(relationship),
          message
        )
    end
  end

  defp check_relationship(_relationship, _module), do: nil

  defp check_change(%{change: {change, opts}} = declaration, action, edges, module)
       when change in [CreateEdge, DestroyEdge] do
    with {:ok, opts} <- change.init(opts),
         :ok <- check_references(opts, action, edges) do
      nil
    else
      {:error, message} ->
        error(
          module,
          [:actions, action.name, :change],
          Entity.anno(declaration) || Entity.anno(action),
          message
        )
    end
  end

  defp check_change(_declaration, _action, _edges, _module), do: nil

  defp check_references(opts, action, edges) do
    cond do
      not MapSet.member?(edges, opts[:edge]) ->
        {:error, "edge change :edge must name a declared edge"}

      not Enum.any?(action.arguments, &(&1.name == opts[:to])) ->
        {:error, "edge change :to must name a declared action argument"}

      true ->
        :ok
    end
  end

  defp error(module, path, location, message),
    do:
      {:error,
       DslError.exception(module: module, path: path, location: location, message: message)}
end

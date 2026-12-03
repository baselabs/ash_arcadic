# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Edge do
  @moduledoc """
  Edge configuration for an ArcadeDB relationship declared in an `arcade do … end`
  block. The `%AshArcadic.Edge{}` struct is the target of the `edge` DSL entity;
  `AshArcadic.Changes.{CreateEdge,DestroyEdge}` read it by `name`.

  `multiple?` selects the write primitive: `false` (default) → idempotent `MERGE`
  (one edge per endpoint pair, label and declared identity values); `true` →
  `CREATE` (parallel edges without an identity).
  """

  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.Changes.{CreateEdge, DestroyEdge}

  defstruct [
    :name,
    :label,
    :destination,
    direction: :outgoing,
    properties: [],
    identity: [],
    multiple?: false,
    __identifier__: nil,
    __spark_metadata__: nil
  ]

  @type t :: %__MODULE__{
          name: atom(),
          label: atom(),
          direction: :outgoing | :incoming | :both,
          destination: module(),
          properties: [atom() | {atom(), atom() | {:array, atom()}}],
          identity: [atom()],
          multiple?: boolean()
        }

  @doc false
  def actions(resource, name) do
    for action <- ResourceInfo.actions(resource),
        %{change: {change, opts}} <- ResourceInfo.action_changes(resource, action),
        change in [CreateEdge, DestroyEdge],
        opts[:edge] == name do
      {change, action}
    end
  end

  @doc false
  def property_names(%__MODULE__{properties: properties}) do
    Enum.map(properties, fn
      {name, _type} -> name
      name -> name
    end)
  end
end

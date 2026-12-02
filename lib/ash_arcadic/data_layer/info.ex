# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Info do
  @moduledoc "Introspection for the `arcade do … end` DSL section."
  alias Ash.Resource.Info, as: ResourceInfo
  alias Spark.Dsl.Extension

  @typedoc "A resource module or its DSL state (transformers and verifiers pass the state)."
  @type dsl_or_resource :: Ash.Resource.t() | Spark.Dsl.t()

  @spec client(dsl_or_resource()) :: module() | nil
  def client(resource), do: Extension.get_opt(resource, [:arcade], :client)

  @spec database(dsl_or_resource()) :: String.t() | nil
  def database(resource), do: Extension.get_opt(resource, [:arcade], :database)

  @doc """
  The per-resource default receive timeout (`arcade do timeout <ms> end`), or nil when the
  resource sets none (the client conn's own `timeout:` is then the floor). The data layer
  applies it to every wire call via its per-op conn derivation.
  """
  @spec timeout(dsl_or_resource()) :: pos_integer() | nil
  def timeout(resource), do: Extension.get_opt(resource, [:arcade], :timeout)

  @spec label(Ash.Resource.t()) :: atom() | String.t()
  def label(resource),
    do: Extension.get_opt(resource, [:arcade], :label) || default_label(resource)

  @spec skip(dsl_or_resource()) :: [atom()]
  def skip(resource), do: Extension.get_opt(resource, [:arcade], :skip, [])

  @spec sensitive(dsl_or_resource()) :: [atom()]
  def sensitive(resource), do: Extension.get_opt(resource, [:arcade], :sensitive, [])

  @spec tenant_database(dsl_or_resource()) :: {module(), atom(), list()} | nil
  def tenant_database(resource), do: Extension.get_opt(resource, [:arcade], :tenant_database, nil)

  @doc "Whether schema generation manages this resource."
  @spec migrate?(dsl_or_resource()) :: boolean()
  def migrate?(resource), do: Extension.get_opt(resource, [:arcade], :migrate?, true)

  @doc "Identity indexes managed outside schema generation."
  @spec skip_unique_indexes(dsl_or_resource()) :: [atom()]
  def skip_unique_indexes(resource),
    do: Extension.get_opt(resource, [:arcade], :skip_unique_indexes, [])

  @doc "Additional indexes declared for schema generation."
  @spec custom_indexes(dsl_or_resource()) :: [AshArcadic.CustomIndex.t()]
  def custom_indexes(resource), do: Extension.get_entities(resource, [:arcade, :custom_indexes])

  @doc "Names of live schema objects managed outside AshArcadic."
  @spec external_objects(dsl_or_resource()) :: [String.t()]
  def external_objects(resource),
    do: Extension.get_opt(resource, [:arcade], :external_objects, [], true)

  @spec edges(dsl_or_resource()) :: [AshArcadic.Edge.t()]
  def edges(resource) do
    resource
    |> Extension.get_entities([:arcade])
    |> Enum.filter(&match?(%AshArcadic.Edge{}, &1))
  end

  @spec vector_indexes(dsl_or_resource()) :: [AshArcadic.VectorIndex.t()]
  def vector_indexes(resource) do
    resource
    |> Extension.get_entities([:arcade])
    |> Enum.filter(&match?(%AshArcadic.VectorIndex{}, &1))
  end

  @spec vector_index(dsl_or_resource(), atom()) :: AshArcadic.VectorIndex.t() | nil
  def vector_index(resource, name) when is_atom(name) do
    resource |> vector_indexes() |> Enum.find(&(&1.name == name))
  end

  @spec sparse_vector_indexes(dsl_or_resource()) :: [AshArcadic.SparseVectorIndex.t()]
  def sparse_vector_indexes(resource) do
    resource
    |> Extension.get_entities([:arcade])
    |> Enum.filter(&match?(%AshArcadic.SparseVectorIndex{}, &1))
  end

  @spec sparse_vector_index(dsl_or_resource(), atom()) :: AshArcadic.SparseVectorIndex.t() | nil
  def sparse_vector_index(resource, name) when is_atom(name) do
    resource |> sparse_vector_indexes() |> Enum.find(&(&1.name == name))
  end

  @spec full_text_indexes(dsl_or_resource()) :: [AshArcadic.FullTextIndex.t()]
  def full_text_indexes(resource) do
    resource
    |> Extension.get_entities([:arcade])
    |> Enum.filter(&match?(%AshArcadic.FullTextIndex{}, &1))
  end

  @spec full_text_index(dsl_or_resource(), atom()) :: AshArcadic.FullTextIndex.t() | nil
  def full_text_index(resource, name) when is_atom(name) do
    resource |> full_text_indexes() |> Enum.find(&(&1.name == name))
  end

  @spec attribute_map(dsl_or_resource()) :: %{atom() => String.t()}
  def attribute_map(resource) do
    Extension.get_persisted(resource, :ash_arcadic_attribute_map) || build_attribute_map(resource)
  end

  @doc false
  @spec build_attribute_map(dsl_or_resource()) :: %{atom() => String.t()}
  def build_attribute_map(resource) do
    skip = skip(resource)

    resource
    |> ResourceInfo.attributes()
    |> Enum.reject(&(&1.name in skip))
    |> Map.new(&{&1.name, property_name(&1)})
  end

  @doc false
  def property_name(%{name: name} = attribute),
    do: to_string(Map.get(attribute, :source) || name)

  @doc false
  def property_name(nil, field), do: field

  def property_name(resource, field) when is_atom(field) or is_binary(field) do
    case ResourceInfo.attribute(resource, field) do
      nil -> field
      attribute -> property_name(attribute)
    end
  end

  def property_name(_resource, field), do: field

  @spec attribute_types(dsl_or_resource()) :: %{atom() => {Ash.Type.t(), keyword()}}
  def attribute_types(resource) do
    Extension.get_persisted(resource, :ash_arcadic_attribute_types) ||
      build_attribute_types(resource)
  end

  @doc false
  @spec build_attribute_types(dsl_or_resource()) :: %{atom() => {Ash.Type.t(), keyword()}}
  def build_attribute_types(resource) do
    resource
    |> ResourceInfo.attributes()
    |> Map.new(&{&1.name, {&1.type, &1.constraints}})
  end

  @doc """
  Whether `field` is a STORED ArcadeDB property — a declared attribute NOT in `skip`. It is the
  only kind of field a `n.<field>` Cypher reference (sort or a value-reading aggregate) can name.
  False for a calculation/aggregate NAME (not a declared attribute at all) and for a
  declared-but-skipped attribute (never persisted as a property). Drives the fail-closed guards
  on the record-read sort path (`sort/3`), the aggregate `:first` sort path, and the aggregate
  value-reading field: a non-stored field fails LOUD value-free rather than emitting `n.<field>`
  against a non-existent property, which ArcadeDB treats as null (a silently arbitrary sort /
  a silent default aggregate value).
  """
  @spec stored_field?(dsl_or_resource(), atom()) :: boolean()
  def stored_field?(resource, field) when is_atom(field),
    do: not is_nil(ResourceInfo.attribute(resource, field)) and field not in skip(resource)

  @doc """
  Whether `field` may be translated into a Cypher VALUE expression — a stored property
  (`stored_field?/2`) that is not `sensitive` (app-side-encrypted binary; a plaintext op over
  ciphertext is meaningless). The classification predicate for Cypher value-translation.
  `Query.Expression`'s Ref guard uses it; `Filter.filterable_field?/2` is unified onto it in the
  filter-wiring task, eliminating the S6 divergence class
  (`project_filter_guard_presence_predicate_coverage`). Presence (`is_nil`) uses `stored_field?/2`
  alone — a sensitive field IS presence-checkable (the documented oracle, D9).
  """
  @spec value_translatable_field?(dsl_or_resource(), atom()) :: boolean()
  def value_translatable_field?(resource, field) when is_atom(field),
    do: stored_field?(resource, field) and field not in sensitive(resource)

  defp default_label(resource), do: resource |> Module.split() |> List.last()
end

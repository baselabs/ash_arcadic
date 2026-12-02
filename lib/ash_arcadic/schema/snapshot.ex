# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Snapshot do
  @moduledoc false

  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.Changes.{CreateEdge, DestroyEdge}
  alias AshArcadic.DataLayer.Info
  alias AshArcadic.Identifier

  @text_storage ~w(binary ci_string date decimal map naive_datetime naive_datetime_usec string time
                   time_usec utc_datetime utc_datetime_usec uuid)a

  def build(target) do
    target.resources
    |> Enum.flat_map(&declarations/1)
    |> Enum.reduce(%{}, fn {label, type}, acc ->
      Map.update(acc, label, type, &merge_type(&1, type))
    end)
    |> validate_index_names!()
  end

  defp declarations(resource) do
    [{identifier!(Info.label(resource)), vertex(resource)} | edges(resource)]
  end

  defp vertex(resource) do
    tenant = tenant_attribute(resource)
    label = identifier!(Info.label(resource))

    %{
      "kind" => "VERTEX",
      "properties" => vertex_properties(resource),
      "indexes" => indexes(resource, label, tenant)
    }
  end

  defp vertex_properties(resource) do
    resource
    |> ResourceInfo.attributes()
    |> Enum.reject(&(&1.name in Info.skip(resource)))
    |> Enum.reduce(%{}, fn attr, properties ->
      name = identifier!(Info.property_name(attr))
      type = storage_type!(attr.type, attr.constraints)
      property = property(type, physical_type(resource, attr.name, type), not attr.allow_nil?)
      value = Map.put(property, "attributes", [Atom.to_string(attr.name)])

      if Map.has_key?(properties, name) do
        Mix.raise("Multiple stored attributes map to one physical property.")
      end

      Map.put(properties, name, value)
    end)
  end

  defp physical_type(resource, name, type) do
    sparse = Info.sparse_vector_indexes(resource)

    cond do
      Enum.any?(sparse, &(&1.tokens == name)) -> "ARRAY_OF_INTEGERS"
      Enum.any?(sparse, &(&1.weights == name)) -> "ARRAY_OF_FLOATS"
      Info.vector_index(resource, name) -> "ARRAY_OF_FLOATS"
      true -> ddl_type(type)
    end
  end

  defp indexes(resource, label, tenant) do
    skip = Info.skip_unique_indexes(resource)
    identities = ResourceInfo.identities(resource)
    declared = Enum.map(identities, & &1.name)

    unless Enum.all?(skip, &(&1 in declared)) do
      Mix.raise("skip_unique_indexes must list declared identities.")
    end

    definitions =
      identities
      |> Enum.with_index(1)
      |> Enum.reject(fn {identity, _} -> identity.name in skip end)
      |> Enum.map(fn {identity, ordinal} ->
        identity_index(resource, label, tenant, identity, ordinal)
      end)

    tenant_indexes = if tenant, do: tenant_indexes(resource, label, tenant), else: []

    (primary_index(resource, label, tenant) ++
       definitions ++
       tenant_indexes ++
       search_indexes(resource, label) ++ custom_indexes(resource, label))
    |> merge_indexes()
  end

  defp primary_index(resource, label, tenant) do
    case ResourceInfo.primary_key(resource) do
      [] ->
        []

      keys ->
        [index(label, physical_fields!(resource, add_tenant(keys, tenant)), "UNIQUE", "ERROR")]
    end
  end

  defp tenant_indexes(resource, label, tenant),
    do: [index(label, physical_fields!(resource, [tenant]), "NOTUNIQUE", "SKIP")]

  defp identity_index(resource, label, tenant, identity, ordinal) do
    keys =
      if identity.all_tenants? || is_nil(tenant),
        do: identity.keys,
        else: Enum.uniq(identity.keys ++ [tenant])

    case identity_refusal(resource, identity, keys) do
      nil ->
        fields = physical_fields!(resource, keys)
        nulls = if identity.nils_distinct?, do: "SKIP", else: "ERROR"
        index(label, fields, "UNIQUE", nulls)

      reason ->
        identity_error!(ordinal, reason)
    end
  end

  defp identity_refusal(resource, identity, keys) do
    cond do
      identity.where ->
        "has a filter"

      cross_database?(resource, identity) ->
        "requires uniqueness across context databases"

      not stored_keys?(resource, keys) ->
        "includes a calculated or non-stored key"

      equal_nulls_on_nullable?(resource, identity, keys) ->
        "requires equal nulls on a nullable key"

      true ->
        nil
    end
  end

  @spec identity_error!(pos_integer(), String.t()) :: no_return()
  defp identity_error!(ordinal, reason) do
    Mix.raise("Identity ##{ordinal} #{reason}. Use skip_unique_indexes to manage it separately.")
  end

  defp cross_database?(resource, identity),
    do: identity.all_tenants? == true and ResourceInfo.multitenancy_strategy(resource) == :context

  defp stored_keys?(_resource, []), do: false
  defp stored_keys?(resource, keys), do: Enum.all?(keys, &Info.stored_field?(resource, &1))

  defp equal_nulls_on_nullable?(resource, identity, keys),
    do: not identity.nils_distinct? and nullable?(resource, keys)

  defp nullable?(resource, keys),
    do: Enum.any?(keys, &ResourceInfo.attribute(resource, &1).allow_nil?)

  defp add_tenant(keys, nil), do: keys
  defp add_tenant(keys, tenant), do: Enum.uniq([tenant | keys])

  defp tenant_attribute(resource) do
    if ResourceInfo.multitenancy_strategy(resource) == :attribute do
      ResourceInfo.multitenancy_attribute(resource)
    end
  end

  defp search_indexes(resource, label) do
    dense =
      Enum.map(Info.vector_indexes(resource), fn spec ->
        fields = physical_fields!(resource, [spec.name])

        index(label, fields, "LSM_VECTOR")
        |> Map.put("dimensions", spec.dimensions)
        |> Map.put("similarity", Atom.to_string(spec.similarity))
      end)

    sparse =
      Enum.map(Info.sparse_vector_indexes(resource), fn spec ->
        index(label, physical_fields!(resource, [spec.tokens, spec.weights]), "LSM_SPARSE_VECTOR")
      end)

    text =
      Enum.map(Info.full_text_indexes(resource), fn spec ->
        index(label, physical_fields!(resource, spec.properties), "FULL_TEXT")
      end)

    dense ++ sparse ++ text
  end

  defp custom_indexes(resource, label) do
    Enum.map(Info.custom_indexes(resource), fn spec ->
      fields = physical_fields!(resource, spec.fields)
      kind = if spec.unique?, do: "UNIQUE", else: "NOTUNIQUE"
      nulls = spec.nulls |> Atom.to_string() |> String.upcase()
      definition = index(label, fields, kind, nulls)

      if is_nil(spec.name) do
        definition
      else
        Map.merge(definition, %{"name" => identifier!(spec.name), "explicit" => true})
      end
    end)
  end

  defp index(label, fields, kind, nulls \\ nil) do
    %{
      "name" => label <> "[" <> Enum.join(fields, ",") <> "]",
      "kind" => kind,
      "fields" => fields,
      "nulls" => nulls,
      "explicit" => false
    }
  end

  defp physical_fields!(resource, keys) do
    if keys == [] or Enum.uniq(keys) != keys or
         Enum.any?(keys, &(not Info.stored_field?(resource, &1))) do
      Mix.raise("Schema indexes require distinct stored attributes.")
    end

    Enum.map(keys, &identifier!(Info.property_name(resource, &1)))
  end

  defp edges(resource) do
    Enum.map(Info.edges(resource), fn edge ->
      label = identifier!(edge.label)
      {discriminator, properties} = edge_properties(resource, edge)
      keys = Enum.map(edge.identity, &identifier!/1)
      fields = ["@out", "@in" | keys]

      fields = if discriminator && keys != [], do: fields ++ [discriminator], else: fields
      indexes = if edge.multiple?, do: [], else: [index(label, fields, "UNIQUE", "ERROR")]

      {label,
       %{
         "kind" => "EDGE",
         "properties" => properties,
         "indexes" => indexes,
         "edge_contract" => [edge.multiple?, keys, discriminator]
       }}
    end)
  end

  defp edge_properties(resource, edge) do
    actions = edge_actions(resource, edge.name)

    properties =
      Map.new(edge.properties, fn
        {key, type} ->
          storage = storage_type!(Ash.Type.get_type(type), [])
          Enum.each(actions, &verify_argument!(&1, key, storage, edge.identity))
          {identifier!(key), property(storage, ddl_type(storage), key in edge.identity)}

        _ ->
          Mix.raise("Schema generation requires a declared type for every edge property.")
      end)

    case tenant_attribute(resource) do
      nil -> {nil, properties}
      name -> edge_discriminator(resource, name, properties)
    end
  end

  defp edge_discriminator(resource, name, properties) do
    attr = ResourceInfo.attribute(resource, name)
    physical = identifier!(Info.property_name(attr))
    storage = storage_type!(attr.type, attr.constraints)

    if Map.has_key?(properties, physical) do
      Mix.raise("An edge property conflicts with its tenant discriminator.")
    end

    {physical, Map.put(properties, physical, property(storage, ddl_type(storage), true))}
  end

  defp edge_actions(resource, name) do
    for action <- ResourceInfo.actions(resource),
        %{change: {change, opts}} <- ResourceInfo.action_changes(resource, action),
        change in [CreateEdge, DestroyEdge],
        opts[:edge] == name do
      {change, action}
    end
  end

  defp verify_argument!({DestroyEdge, action}, key, storage, identity) do
    if key in identity, do: verify_argument!({CreateEdge, action}, key, storage, identity)
  end

  defp verify_argument!({CreateEdge, action}, key, storage, _identity) do
    case Enum.find(action.arguments, &(&1.name == key)) do
      %{type: type, constraints: constraints} ->
        unless storage_type!(type, constraints) == storage do
          Mix.raise("An edge property disagrees with its action argument storage type.")
        end

      nil ->
        Mix.raise("A managed edge property has no same-named action argument.")
    end
  end

  defp property(storage, ddl, required),
    do: %{"storage" => storage, "type" => ddl, "required" => required, "attributes" => []}

  defp storage_type!(type, constraints) do
    storage = type |> Ash.Type.storage_type(constraints) |> storage_signature()
    _ = ddl_type(storage)
    storage
  rescue
    _ -> Mix.raise("A stored field has no supported ArcadeDB schema type.")
  end

  defp storage_signature({:array, subtype}), do: [storage_signature(subtype)]
  defp storage_signature(subtype) when is_atom(subtype), do: Atom.to_string(subtype)

  for type <- @text_storage do
    defp ddl_type(unquote(Atom.to_string(type))), do: "STRING"
  end

  defp ddl_type("integer"), do: "LONG"
  defp ddl_type("float"), do: "DOUBLE"
  defp ddl_type("boolean"), do: "BOOLEAN"
  defp ddl_type("vector"), do: "ARRAY_OF_FLOATS"

  defp ddl_type([subtype]) do
    _ = ddl_type(subtype)
    "LIST"
  end

  defp merge_type(left, right) do
    if left["kind"] != right["kind"] or left["edge_contract"] != right["edge_contract"] or
         property_contract(left) != property_contract(right) do
      Mix.raise("Resources disagree on the physical schema for a shared label.")
    end

    properties =
      Map.merge(left["properties"], right["properties"], fn _key, a, b ->
        aliases = Enum.sort(Enum.uniq(a["attributes"] ++ b["attributes"]))
        Map.put(a, "attributes", aliases)
      end)

    left
    |> Map.put("properties", properties)
    |> Map.put("indexes", merge_indexes(left["indexes"] ++ right["indexes"]))
  end

  defp property_contract(type),
    do:
      Map.new(type["properties"], fn {name, property} ->
        {name, Map.delete(property, "attributes")}
      end)

  defp merge_indexes(indexes) do
    indexes
    |> Enum.uniq()
    |> Enum.group_by(& &1["name"])
    |> Enum.map(fn {_name, group} -> merge_index(group) end)
    |> Enum.sort_by(& &1["name"])
    |> require_distinct_fields!()
  end

  defp require_distinct_fields!(indexes) do
    fields = Enum.map(indexes, & &1["fields"])

    if Enum.uniq(fields) != fields do
      Mix.raise("ArcadeDB requires one index per ordered property list.")
    end

    indexes
  end

  defp merge_index([single]), do: single

  defp merge_index(group) do
    case Enum.split_with(group, &(&1["kind"] == "UNIQUE" and not &1["explicit"])) do
      {[unique], [%{"kind" => "NOTUNIQUE", "explicit" => false}]} ->
        unique

      {[%{"nulls" => "ERROR"} = unique, %{"nulls" => "SKIP"}], []} ->
        unique

      {[%{"nulls" => "SKIP"}, %{"nulls" => "ERROR"} = unique], []} ->
        unique

      _ ->
        Mix.raise("Index declarations conflict on a physical index name.")
    end
  end

  defp validate_index_names!(schema) do
    indexes = Enum.flat_map(schema, fn {_label, type} -> type["indexes"] end)
    names = Enum.map(indexes, & &1["name"])

    if Enum.uniq(names) != names do
      Mix.raise("Index names must be unique within a schema target.")
    end

    schema
  end

  defp identifier!(identifier) do
    if Identifier.valid?(identifier) do
      to_string(identifier)
    else
      Mix.raise("Invalid schema identifier.")
    end
  end
end

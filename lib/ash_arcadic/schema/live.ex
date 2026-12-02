# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Live do
  @moduledoc false

  alias Arcadic.Schema
  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.DataLayer.Info
  alias AshArcadic.Identifier

  @internal_types ~w(_arcadic_migrations _arcadic_migration_lock)
  @object_name ~r/\A[A-Za-z][A-Za-z0-9_]{0,127}(?:\.[A-Za-z][A-Za-z0-9_]{0,127}|\[(?:@out|@in|[A-Za-z][A-Za-z0-9_]{0,127})(?:,(?:@out|@in|[A-Za-z][A-Za-z0-9_]{0,127}))*\])?\z/

  def inspect_schema(conn, snapshot, target) do
    exclusions = exclusions(target)

    with {:ok, types} <- Schema.types(conn),
         {:ok, indexes} <- Schema.indexes(conn),
         {expected, settings} = expected_objects(snapshot),
         {:ok, setting_changes} <- compare_index_settings(conn, settings, indexes) do
      live = live_objects(types, indexes, MapSet.new(exclusions), expected)

      {unobservable, mismatches} =
        Enum.split_with(setting_changes, &match?({:unobservable, _, _}, &1))

      {:ok, differences(expected, live) ++ mismatches, unobservable}
    end
  end

  defp exclusions(target) do
    resources = target.resources ++ target.unmanaged_resources
    objects = Enum.flat_map(resources, &Info.external_objects/1)

    Enum.flat_map(target.unmanaged_resources, fn resource ->
      [to_string(Info.label(resource)) | Enum.map(Info.edges(resource), &to_string(&1.label))]
    end) ++ objects
  end

  def duplicates(conn, resources, snapshot) do
    resources
    |> Enum.filter(&(ResourceInfo.multitenancy_strategy(&1) == :attribute))
    |> Enum.map(&primary_key/1)
    |> Enum.uniq()
    |> Enum.filter(&stored_key?(snapshot, &1))
    |> Enum.reduce_while({:ok, []}, &scan_duplicates(conn, &1, &2))
  end

  defp primary_key(resource) do
    tenant = Info.property_name(resource, ResourceInfo.multitenancy_attribute(resource))
    keys = Enum.map(ResourceInfo.primary_key(resource), &Info.property_name(resource, &1))
    {to_string(Info.label(resource)), tenant, keys}
  end

  defp stored_key?(snapshot, {label, tenant, keys}) do
    properties = get_in(snapshot, [label, "properties"]) || %{}
    keys != [] and Enum.all?([tenant | keys], &Map.has_key?(properties, &1))
  end

  defp scan_duplicates(conn, {label, tenant, keys}, {:ok, warnings}) do
    case duplicate_keys?(conn, label, keys, distinct_by: tenant) do
      {:ok, false} -> {:cont, {:ok, warnings}}
      {:ok, true} -> {:cont, {:ok, [{:cross_tenant_primary_keys, :type, label} | warnings]}}
      {:error, _} = error -> {:halt, error}
    end
  end

  def duplicate_keys?(conn, label, keys, opts) do
    columns = Enum.map_join(keys, ", ", &quote_index_field/1)
    distinct_by = opts[:distinct_by]

    count =
      if distinct_by, do: "count(distinct(#{quote_identifier(distinct_by)}))", else: "count(*)"

    # SKIP and INDEX allow repeated all-null keys. Partially null keys still collide.
    joiner = if opts[:nulls] in ["SKIP", "INDEX"], do: " OR ", else: " AND "

    present =
      [distinct_by | keys]
      |> Enum.reject(&is_nil/1)
      |> Enum.map_join(joiner, &(quote_index_field(&1) <> " IS NOT NULL"))

    statement =
      "SELECT 1 AS present FROM (SELECT #{count} AS key_count FROM #{quote_identifier(label)} " <>
        "WHERE #{present} GROUP BY #{columns}) WHERE key_count > 1 LIMIT 1"

    case Arcadic.query(conn, statement, %{}, language: "sql") do
      {:ok, rows} -> {:ok, rows != []}
      {:error, _} = error -> error
    end
  end

  defp quote_index_field(name) when name in ["@out", "@in"], do: "`#{name}`"
  defp quote_index_field(name), do: quote_identifier(name)

  defp quote_identifier(name), do: "`#{Identifier.validate!(name)}`"

  defp expected_objects(snapshot) do
    Enum.reduce(snapshot, {%{}, %{}}, fn {name, spec}, {objects, settings} ->
      fingerprint = {spec["kind"], [], false, false, spec["kind"] == "EDGE"}
      objects = Map.put(objects, {:type, name}, fingerprint)
      objects = Enum.reduce(spec["properties"], objects, &expected_property(name, &1, &2))
      Enum.reduce(spec["indexes"], {objects, settings}, &expected_index(name, &1, &2))
    end)
  end

  defp expected_property(label, {name, spec}, objects) do
    required = spec["required"]

    Map.put(objects, {:property, label <> "." <> name}, {spec["type"], required, required, []})
  end

  defp expected_index(label, index, {objects, settings}) do
    name = index["name"]
    {kind, unique?} = index_kind(index["kind"])
    fingerprint = {label, kind, unique?, true, true, index["fields"], index["nulls"]}
    objects = Map.put(objects, {:index, name}, fingerprint)

    {objects, Map.put(settings, name, index_settings(index))}
  end

  defp index_settings(%{"kind" => "LSM_VECTOR", "dimensions" => size, "similarity" => metric}),
    do: [{"dimensions", size}, {"similarity", String.upcase(metric)}]

  # DDL without analyzer metadata selects ArcadeDB's default for indexing and querying.
  defp index_settings(%{"kind" => "FULL_TEXT"}), do: [{"analyzer", "STANDARD"}]
  defp index_settings(_), do: []

  defp index_kind("UNIQUE"), do: {"LSM_TREE", true}
  defp index_kind("NOTUNIQUE"), do: {"LSM_TREE", false}
  defp index_kind(kind), do: {kind, false}

  defp live_objects(types, indexes, exclusions, expected) do
    type_objects = Enum.reduce(types, %{}, &live_type(&1, &2, exclusions, expected))

    indexes
    |> logical_indexes()
    |> Enum.reduce(type_objects, &live_index(&1, &2, exclusions, expected))
  end

  defp live_type(%{"name" => label} = type, objects, exclusions, expected) do
    key = {:type, label}

    if included?(key, label, exclusions, expected) do
      fingerprint =
        {upcase(type["type"]), Enum.sort(type["parentTypes"] || []), type["lightweight"] == true,
         type["unique"] == true, type["bidirectional"] == true}

      type
      |> Map.get("properties", [])
      |> Enum.reduce(
        Map.put(objects, key, fingerprint),
        &live_property(label, &1, &2, exclusions, expected)
      )
    else
      objects
    end
  end

  defp live_property(label, property, objects, exclusions, expected) do
    key = {:property, label <> "." <> property["name"]}

    constraints =
      Map.take(property, ~w(ofType readOnly hidden external compression min max default regexp))
      |> Enum.sort()

    fingerprint =
      {upcase(property["type"]), property["mandatory"] == true, property["notNull"] == true,
       constraints}

    if included?(key, label, exclusions, expected),
      do: Map.put(objects, key, fingerprint),
      else: objects
  end

  defp live_index(index, objects, exclusions, expected) do
    key = {:index, index["name"]}
    label = index["typeName"]

    nulls =
      if match?({_, _, _, _, _, _, nil}, expected[key]), do: nil, else: index["nullStrategy"]

    fingerprint =
      {label, index["indexType"], index["unique"], index["valid"], index["automatic"],
       List.flatten(index["properties"] || []), nulls}

    if included?(key, label, exclusions, expected),
      do: Map.put(objects, key, fingerprint),
      else: objects
  end

  defp included?({_kind, name} = key, label, exclusions, expected) do
    Map.has_key?(expected, key) or
      (label not in @internal_types and not MapSet.member?(exclusions, label) and
         not MapSet.member?(exclusions, name))
  end

  defp logical_indexes(indexes), do: Enum.reject(indexes, &Map.has_key?(&1, "fileId"))

  defp differences(expected, live) do
    (Map.keys(expected) ++ Map.keys(live))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn {kind, name} = key ->
      case {Map.fetch(expected, key), Map.fetch(live, key)} do
        {{:ok, same}, {:ok, same}} -> []
        {{:ok, _}, :error} -> [{:missing, kind, safe_name(name)}]
        {:error, {:ok, _}} -> [{:unexpected, kind, safe_name(name)}]
        {{:ok, _}, {:ok, _}} -> [{:changed, kind, safe_name(name)}]
      end
    end)
  end

  defp compare_index_settings(conn, settings, indexes) do
    indexes = indexes |> logical_indexes() |> Map.new(&{&1["name"], &1})

    settings
    |> Enum.sort()
    |> Enum.reduce_while({:ok, []}, &inspect_index(conn, &1, indexes, &2))
  end

  defp inspect_index(_conn, {_name, []}, _indexes, acc), do: {:cont, acc}

  defp inspect_index(conn, {name, requirements}, indexes, {:ok, changes}) do
    case Map.fetch(indexes, name) do
      {:ok, %{"valid" => true} = index} ->
        case index_details(conn, name, index) do
          {:ok, actual} -> {:cont, {:ok, changes ++ compare_settings(name, requirements, actual)}}
          {:error, _} = error -> {:halt, error}
        end

      _ ->
        {:cont, {:ok, changes}}
    end
  end

  defp index_details(conn, name, %{"indexType" => "LSM_VECTOR"} = index) do
    if valid_object_name?(name) do
      case Arcadic.query(conn, "SELECT FROM schema:index:`#{name}`", %{}, language: "sql") do
        {:ok, [details]} -> {:ok, Map.merge(index, details)}
        {:ok, _} -> {:error, :schema_index_mismatch}
        {:error, _} = error -> error
      end
    else
      {:error, :schema_index_mismatch}
    end
  end

  defp index_details(_conn, _name, index), do: {:ok, index}

  defp compare_settings(name, requirements, actual) do
    Enum.flat_map(requirements, fn {setting, expected} ->
      reference = name <> ":" <> setting

      case Map.fetch(actual, setting) do
        {:ok, observed} when observed == expected ->
          []

        {:ok, observed} when is_binary(observed) ->
          different_setting(observed, expected, reference)

        {:ok, _} ->
          [{:changed, :index, reference}]

        :error ->
          [{:unobservable, :index, reference}]
      end
    end)
  end

  defp different_setting(observed, expected, reference) do
    if upcase(observed) == expected, do: [], else: [{:changed, :index, reference}]
  end

  defp upcase(value) when is_binary(value), do: String.upcase(value)
  defp upcase(_value), do: nil

  defp safe_name(name) when is_binary(name) do
    if valid_object_name?(name), do: name, else: "(redacted)"
  end

  defp safe_name(_), do: "(redacted)"

  defp valid_object_name?(name), do: byte_size(name) <= 4096 and Regex.match?(@object_name, name)
end

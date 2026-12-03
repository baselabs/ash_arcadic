# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Plan do
  @moduledoc false

  alias AshArcadic.OrderedDecimal

  def build(previous, current, allow_data_change?) do
    data_changes = data_changes(previous, current)
    decimal_fields = decimal_format_changes(previous, current)

    if (data_changes != [] or decimal_fields != []) and not allow_data_change? do
      Mix.raise(
        "A property source, storage type or encoding changed. Pass --allow-data-change to author data steps."
      )
    end

    %{
      up: operations(previous, current),
      down: operations(current, previous),
      data_changes: data_changes,
      decimal_fields: decimal_fields
    }
  end

  defp operations(from, to) do
    labels = from |> Map.merge(to) |> Map.keys() |> Enum.sort()
    changed = Enum.map(labels, &{&1, Map.get(from, &1), Map.get(to, &1)})

    Enum.flat_map(changed, fn {label, before, after_type} ->
      transition(label, before, after_type)
    end)
    |> Enum.sort_by(&phase/1)
  end

  defp transition(_label, nil, nil), do: []

  defp transition(label, nil, type) do
    [{:create_type, label, type["kind"]}] ++
      index_operations(label, [], type["indexes"], []) ++
      property_operations(label, %{}, type["properties"])
  end

  defp transition(label, type, nil) do
    [{:drop_type, label, type["kind"]}]
  end

  defp transition(label, before, after_type) do
    if before["kind"] != after_type["kind"] do
      Mix.raise("A managed label cannot change between vertex and edge types.")
    end

    properties = property_operations(label, before["properties"], after_type["properties"])

    replaced =
      for {:create_property, _, name, _} <- properties,
          Map.has_key?(before["properties"], name),
          do: name

    drops =
      Enum.map(properties, fn
        {:drop_property, ^label, name, property} ->
          {:drop_property, label, name, property, name in replaced}

        other ->
          other
      end)

    index_operations(label, before["indexes"], after_type["indexes"], replaced) ++ drops
  end

  defp property_operations(label, from, to) do
    from
    |> Map.merge(to)
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(fn name ->
      property_transition(label, name, Map.get(from, name), Map.get(to, name))
    end)
  end

  defp property_transition(label, name, nil, after_prop),
    do: [{:create_property, label, name, after_prop}]

  defp property_transition(label, name, before, nil),
    do: [{:drop_property, label, name, before}]

  defp property_transition(label, name, before, after_prop) do
    cond do
      storage_changed?(before, after_prop) ->
        [{:drop_property, label, name, before}, {:create_property, label, name, after_prop}]

      before["required"] != after_prop["required"] ->
        [{:require_property, label, name, after_prop}]

      true ->
        []
    end
  end

  defp index_operations(label, from, to, fields) do
    before = Map.new(from, &{&1["name"], &1})
    after_indexes = Map.new(to, &{&1["name"], &1})

    Enum.each(from, &check_index_replacement!(&1, after_indexes, to))

    removed = Enum.filter(from, &index_affected?(&1, after_indexes, fields))
    added = Enum.filter(to, &index_affected?(&1, before, fields))

    Enum.map(removed, &{:drop_index, label, &1, touches?(&1, fields)}) ++
      Enum.map(added, &{:create_index, label, &1})
  end

  defp check_index_replacement!(old, by_name, indexes) do
    same_name = by_name[old["name"]]
    same_fields = Enum.find(indexes, &(&1["fields"] == old["fields"]))

    if (same_name && same_name != old) || (same_fields && same_fields != old) do
      Mix.raise("An index replacement requires a different name and ordered property list.")
    end
  end

  defp index_affected?(index, other, fields),
    do: not Map.has_key?(other, index["name"]) or touches?(index, fields)

  defp touches?(index, fields), do: Enum.any?(index["fields"], &(&1 in fields))

  defp phase({:drop_index, _, _, true}), do: 0
  defp phase({:drop_property, _, _, _, true}), do: 2
  defp phase({:create_type, _, "VERTEX"}), do: 3
  defp phase({:create_type, _, "EDGE"}), do: 4
  defp phase({:create_property, _, _, _}), do: 5
  defp phase({:require_property, _, _, _}), do: 6
  defp phase({:create_index, _, _}), do: 7
  defp phase({:drop_index, _, _, false}), do: 8
  defp phase({:drop_property, _, _, _, false}), do: 9
  defp phase({:drop_type, _, "EDGE"}), do: 10
  defp phase({:drop_type, _, "VERTEX"}), do: 11

  defp decimal_format_changes(from, to) do
    format = OrderedDecimal.format()

    for {label, type} <- Enum.sort(from),
        {name, %{"storage" => "decimal"} = before} <- Enum.sort(type["properties"]),
        %{"storage" => "decimal", "encoding" => ^format} <- [
          get_in(to, [label, "properties", name])
        ],
        before["encoding"] != format,
        do: {label, name}
  end

  defp data_changes(from, to) do
    from
    |> Enum.sort()
    |> Enum.flat_map(fn {label, type} ->
      previous = type["properties"]
      current = get_in(to, [label, "properties"]) || %{}
      property_changes(label, previous, current)
    end)
    |> Enum.uniq()
  end

  defp property_changes(label, previous, current) do
    sources = attribute_sources(current)

    previous
    |> Enum.sort()
    |> Enum.flat_map(fn {name, old} ->
      renamed? = Enum.any?(old["attributes"], &(Map.get(sources, &1) not in [nil, name]))
      type_changed? = current[name] && storage_changed?(old, current[name])
      if renamed? or type_changed?, do: [{label, name}], else: []
    end)
  end

  defp attribute_sources(properties) do
    Enum.reduce(properties, %{}, fn {name, property}, sources ->
      Enum.reduce(property["attributes"], sources, &Map.put(&2, &1, name))
    end)
  end

  defp storage_changed?(left, right),
    do: left["storage"] != right["storage"] or left["type"] != right["type"]
end

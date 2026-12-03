# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Migration do
  @moduledoc """
  Executes schema plans embedded in generated Arcadic migrations. Operations use the
  connection supplied by the migrator so its lease guards every database statement.
  """

  alias Arcadic.{Error, Schema, TransportError}
  alias AshArcadic.Identifier
  alias AshArcadic.OrderedDecimal
  alias AshArcadic.Schema.Live

  @doc "Preflight all operations before changing schema."
  def preflight(conn, operations) do
    with {:ok, types} <- Schema.types(conn),
         {:ok, indexes} <- live_indexes(conn, operations) do
      state = {Map.new(types, &{&1["name"], &1}), indexes}
      each(operations, &preflight_operation(conn, state, &1))
    end
    |> redact()
  end

  @doc "Execute a schema plan after any supplied prerequisite steps succeed in order."
  def execute(conn, operations, prerequisites \\ []) do
    case each(prerequisites, & &1.(conn)) do
      :ok -> each(operations, &execute_operation(conn, &1)) |> redact()
      {:error, %TransportError{}} = error -> redact(error)
      {:error, _} = error -> error
    end
  end

  @doc "Refuse the generated data-change stub when any affected property has stored values."
  def empty_properties(conn, fields) do
    with {:ok, rows} <- Schema.types(conn) do
      types = MapSet.new(rows, & &1["name"])

      each(fields, &require_empty_property(conn, types, &1))
    end
    |> redact()
  end

  @doc "Verify ordered Decimal keys on the migration connection before recording the format change."
  def ordered_decimals(conn, fields) do
    with {:ok, rows} <- Schema.types(conn) do
      types = MapSet.new(rows, & &1["name"])

      each(fields, &require_ordered_decimal(conn, types, &1))
    end
    |> redact()
  end

  defp require_ordered_decimal(conn, types, {label, name}) do
    if MapSet.member?(types, label) do
      field = quoted(name)

      statement =
        "SELECT #{field} AS stored FROM #{quoted(label)} WHERE #{field} IS NOT NULL " <>
          "ORDER BY @rid SKIP :offset LIMIT :limit"

      verify_decimal_page(conn, statement, 0)
    else
      :ok
    end
  end

  defp verify_decimal_page(conn, statement, offset) do
    limit = 1_000

    with {:ok, rows} <-
           Arcadic.query(conn, statement, %{"offset" => offset, "limit" => limit},
             language: "sql"
           ),
         :ok <- each(rows, &verify_decimal_row/1) do
      if length(rows) == limit,
        do: verify_decimal_page(conn, statement, offset + limit),
        else: :ok
    end
  end

  defp verify_decimal_row(row) do
    case OrderedDecimal.decode(row["stored"]) do
      {:ok, _} -> :ok
      :error -> {:error, :invalid_decimal_encoding}
    end
  end

  defp require_empty_property(conn, types, {label, name}) do
    if MapSet.member?(types, label) do
      require_empty(conn, label, "#{quoted(name)} IS NOT NULL", :populated_property)
    else
      :ok
    end
  end

  defp live_indexes(conn, operations) do
    if Enum.any?(operations, &(elem(&1, 0) in [:create_index, :drop_index])) do
      logical_indexes(conn, [])
    else
      {:ok, []}
    end
  end

  defp logical_indexes(conn, opts) do
    with {:ok, rows} <- Schema.indexes(conn, opts) do
      {:ok, Enum.reject(rows, &Map.has_key?(&1, "fileId"))}
    end
  end

  defp preflight_operation(conn, {types, _}, {:drop_type, label, kind}) do
    with :ok <- check_type(types[label], kind) do
      if types[label], do: require_empty(conn, label, nil, :populated_type), else: :ok
    end
  end

  defp preflight_operation(_conn, {types, _}, {:create_type, label, kind}),
    do: check_type(types[label], kind)

  defp preflight_operation(conn, {types, _}, {:create_property, label, name, property}),
    do: preflight_property(conn, types[label], label, name, property)

  defp preflight_operation(conn, {types, _}, {:require_property, label, name, property}),
    do: preflight_property(conn, types[label], label, name, property)

  defp preflight_operation(_conn, {types, _}, {:drop_property, label, name, property, _early}),
    do: check_property(types[label], name, property)

  defp preflight_operation(_conn, {_, indexes}, {:drop_index, label, index, _early}),
    do: check_index(indexes, label, index)

  defp preflight_operation(conn, {types, indexes}, {:create_index, label, index}) do
    with :ok <- check_index(indexes, label, index) do
      if types[label] && index["kind"] == "UNIQUE" do
        check_duplicates(conn, label, index)
      else
        :ok
      end
    end
  end

  defp check_type(nil, _kind), do: :ok

  defp check_type(%{"lightweight" => true}, _kind), do: {:error, :schema_type_mismatch}
  defp check_type(%{"unique" => true}, "EDGE"), do: {:error, :schema_type_mismatch}

  defp check_type(%{"type" => type}, kind) do
    if String.upcase(type) == kind, do: :ok, else: {:error, :schema_type_mismatch}
  end

  defp preflight_property(_conn, nil, _label, _name, _property), do: :ok

  defp preflight_property(conn, type, label, name, property) do
    with :ok <- check_property(type, name, property) do
      if property["required"] do
        require_empty(conn, label, "#{quoted(name)} IS NULL", :required_property_has_nulls)
      else
        :ok
      end
    end
  end

  defp check_property(nil, _name, _property), do: :ok

  defp check_property(type, name, %{"type" => expected}) do
    case Enum.find(type["properties"], &(&1["name"] == name)) do
      nil -> :ok
      %{"type" => storage} when storage == expected -> :ok
      _ -> {:error, :schema_property_mismatch}
    end
  end

  defp check_index(indexes, label, index, if_missing \\ :ok) do
    existing =
      Enum.find(indexes, fn live ->
        live["name"] == index["name"] or
          (live["typeName"] == label and fields(live) == index["fields"])
      end)

    if existing, do: match_index(existing, label, index), else: if_missing
  end

  defp fields(index), do: List.flatten(index["properties"] || [])

  defp match_index(existing, label, index) do
    {kind, unique?} = live_index_kind(index["kind"])
    nulls = index["nulls"]

    checks = [
      existing["typeName"] == label,
      existing["name"] == index["name"],
      existing["indexType"] == kind,
      existing["unique"] == unique?,
      existing["valid"] == true,
      existing["automatic"] == true,
      fields(existing) == index["fields"],
      is_nil(nulls) or existing["nullStrategy"] == nulls
    ]

    if Enum.all?(checks), do: :ok, else: {:error, :schema_index_mismatch}
  end

  defp live_index_kind("UNIQUE"), do: {"LSM_TREE", true}
  defp live_index_kind("NOTUNIQUE"), do: {"LSM_TREE", false}
  defp live_index_kind(kind), do: {kind, false}

  defp check_duplicates(conn, label, %{"fields" => fields, "nulls" => nulls}) do
    case Live.duplicate_keys?(conn, label, fields, nulls: nulls) do
      {:ok, false} -> :ok
      {:ok, true} -> {:error, {:duplicate_index_keys, label}}
      {:error, _} = error -> error
    end
  end

  defp require_empty(conn, label, where, failure) do
    filter = if where, do: " WHERE " <> where, else: ""

    require_no_rows(conn, "SELECT 1 AS present FROM #{quoted(label)}#{filter} LIMIT 1", failure)
  end

  defp require_no_rows(conn, statement, failure) do
    case Arcadic.query(conn, statement, %{}, language: "sql") do
      {:ok, []} -> :ok
      {:ok, [_]} -> {:error, failure}
      {:error, _} = error -> error
    end
  end

  defp execute_operation(conn, {:create_type, label, kind}) when kind in ["VERTEX", "EDGE"],
    do: command(conn, "CREATE #{kind} TYPE #{quoted(label)} IF NOT EXISTS")

  defp execute_operation(conn, {:drop_type, label, _kind}),
    do: command(conn, "DROP TYPE #{quoted(label)} IF EXISTS")

  defp execute_operation(conn, {:create_property, label, name, property}) do
    field = qualified(label, name)
    type = property_type(property["type"])

    create_property(conn, field, type, property["required"])
  end

  defp execute_operation(conn, {:drop_property, label, name, _property, _early}) do
    with {:ok, properties} <- Schema.properties(conn, label) do
      if Enum.any?(properties, &(&1["name"] == name)) do
        command(conn, "DROP PROPERTY #{qualified(label, name)} IF EXISTS")
      else
        :ok
      end
    end
  end

  defp execute_operation(conn, {:require_property, label, name, property}),
    do: set_required(conn, qualified(label, name), property["required"])

  defp execute_operation(conn, {:create_index, label, index}) do
    name = if index["explicit"], do: " " <> quoted(index["name"]), else: ""
    fields = Enum.map_join(index["fields"], ", ", &index_field/1)
    kind = index_kind(index["kind"])
    opts = index_options(index)
    statement = "CREATE INDEX#{name} IF NOT EXISTS ON #{quoted(label)} (#{fields}) #{kind}#{opts}"

    with :ok <- command(conn, statement),
         {:ok, indexes} <- logical_indexes(conn, type: label) do
      check_index(indexes, label, index, {:error, :schema_index_mismatch})
    else
      {:error, %Error{reason: :duplicate_key}} -> {:error, {:duplicate_index_keys, label}}
      {:error, _} = error -> error
    end
  end

  defp execute_operation(conn, {:drop_index, label, index, _early}) do
    name = index_name(label, index)
    command(conn, "DROP INDEX `#{name}` IF EXISTS")
  end

  defp create_property(conn, field, type, required?) do
    statement = "CREATE PROPERTY #{field} IF NOT EXISTS #{type}"

    with :ok <- command(conn, statement) do
      if required?, do: set_required(conn, field, true), else: :ok
    end
  end

  defp set_required(conn, field, required?) when is_boolean(required?) do
    with :ok <- command(conn, "ALTER PROPERTY #{field} MANDATORY #{required?}") do
      command(conn, "ALTER PROPERTY #{field} NOTNULL #{required?}")
    end
  end

  defp command(conn, statement) do
    case Arcadic.command(conn, statement, %{}, language: "sql") do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end

  defp qualified(label, field), do: "#{quoted(label)}.#{quoted(field)}"
  defp quoted(value), do: "`#{Identifier.validate!(value)}`"

  defp index_field(field) when field in ["@out", "@in"], do: "`#{field}`"
  defp index_field(field), do: quoted(field)

  defp index_name(_label, %{"explicit" => true, "name" => name}), do: Identifier.validate!(name)

  defp index_name(label, %{"fields" => fields}) do
    name = Identifier.validate!(label)

    fields =
      Enum.map_join(fields, ",", fn field ->
        if field in ["@out", "@in"], do: field, else: Identifier.validate!(field)
      end)

    name <> "[" <> fields <> "]"
  end

  defp property_type(type)
       when type in ~w(STRING LONG DOUBLE BOOLEAN LIST ARRAY_OF_FLOATS ARRAY_OF_INTEGERS),
       do: type

  defp index_kind(kind)
       when kind in ~w(UNIQUE NOTUNIQUE LSM_VECTOR LSM_SPARSE_VECTOR FULL_TEXT),
       do: kind

  defp index_options(%{"kind" => "LSM_VECTOR", "dimensions" => size, "similarity" => metric})
       when is_integer(size) and size > 0 do
    metric = metric_name(metric)
    " METADATA {dimensions: #{size}, similarity: '#{metric}'}"
  end

  defp index_options(%{"nulls" => nulls}) when nulls in ~w(SKIP ERROR INDEX),
    do: " NULL_STRATEGY " <> nulls

  defp index_options(%{"nulls" => nil}), do: ""

  defp metric_name("cosine"), do: "COSINE"
  defp metric_name("dot_product"), do: "DOT_PRODUCT"
  defp metric_name("euclidean"), do: "EUCLIDEAN"

  defp each(items, fun) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case fun.(item) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp redact({:error, {:duplicate_index_keys, label}}) do
    {:error, {:duplicate_index_keys, Identifier.validate!(label)}}
  end

  defp redact({:error, reason})
       when reason in [
              :duplicate_index_keys,
              :populated_type,
              :populated_property,
              :invalid_decimal_encoding,
              :required_property_has_nulls,
              :schema_type_mismatch,
              :schema_property_mismatch,
              :schema_index_mismatch
            ],
       do: {:error, reason}

  defp redact({:error, %TransportError{}}), do: {:error, :schema_outcome_unknown}

  defp redact({:error, %Error{reason: reason}})
       when reason in [:migration_lease_lost, :partial_commit, :timeout, :unexpected_response],
       do: {:error, :schema_outcome_unknown}

  defp redact({:error, %Error{http_status: status}}) when status in 500..599,
    do: {:error, :schema_outcome_unknown}

  defp redact({:error, _}), do: {:error, :schema_command_failed}
  defp redact(:ok), do: :ok
end

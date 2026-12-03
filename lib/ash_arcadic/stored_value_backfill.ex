# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.StoredValueBackfill do
  @moduledoc """
  Rewrites legacy ArcadeDB properties into the current Ash storage format.

  Run this operation from trusted maintenance code with application and CDC
  writers paused. It updates properties directly, bypassing actions, policies,
  and hooks. Capture independent evidence before upgrading and reuse it for
  retries. See the upgrade guide for supported legacy representations.
  """

  alias Arcadic.Schema
  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.Cast
  alias AshArcadic.Changes.CreateEdge
  alias AshArcadic.DataLayer
  alias AshArcadic.DataLayer.Info
  alias AshArcadic.Edge
  alias AshArcadic.Identifier
  alias AshArcadic.OrderedDecimal
  alias AshArcadic.Telemetry
  alias AshArcadic.Transaction

  @default_batch_size 200
  @max_batch_size 1_000
  @empty_counts %{scanned: 0, records: 0, properties: 0}
  @preflight_key_types ~w(BOOLEAN BYTE SHORT INTEGER LONG FLOAT DOUBLE STRING LINK)
  @options Spark.Options.new!(
             tenant: [type: :any, default: nil],
             edge: [type: :atom, default: nil],
             context: [type: {:custom, __MODULE__, :validate_context, []}, default: %{}],
             batch_size: [type: {:in, 1..@max_batch_size}, default: @default_batch_size],
             dry_run?: [type: :boolean, default: false],
             source: [type: {:fun, 2}, required: true]
           )

  @type evidence :: {:ok, term(), term()} | {:legacy, term()} | :unknown
  @type source :: (String.t(), atom() -> evidence())
  @type counts :: %{
          scanned: non_neg_integer(),
          records: non_neg_integer(),
          properties: non_neg_integer()
        }
  @type reason ::
          :active_transaction
          | :collision
          | :invalid_attribute
          | :invalid_options
          | :invalid_resource
          | :invalid_response
          | :invalid_route
          | :invalid_value
          | :preflight_failed
          | :read_failed
          | :source_failed
          | :source_mismatch
          | :source_required
          | :tenant_required
          | :transaction_failed
          | :unstable_tenant_storage
          | :write_conflict
          | :write_failed

  @doc """
  Backfills the named stored attributes of one resource on one connection route.

    * `:source` is the required snapshot lookup described in the module docs.
    * `:edge` selects a named edge declaration on the resource. In edge mode,
      select scalar Decimal properties by their declared names. Omitting this
      option selects vertex attributes.
    * `:tenant` is required for both `:attribute` and `:context` resources.
      Call once for each tenant. Attribute tenancy requires the discriminator to
      have the same stored scalar representation in both versions.
    * `:context` supplies context for `c:AshArcadic.Client.conn/1`. Defaults to `%{}`.
    * `:batch_size` is the maximum records per page (1–1,000, default 200).
    * `:dry_run?` counts records and properties that would change. Defaults to `false`.

  Select only properties affected by the upgrade. Missing and null properties are
  left alone. Skipped attributes and the tenant discriminator cannot be selected.
  Scalar ciphertext stored as plain `:binary` has the same encoding in both versions.

  Both modes check prospective decimal keys across each covered unique index
  before processing any write pages. A duplicate returns `{:error, :collision}`.
  Use a maintenance connection with read access to the full index scope.
  See the upgrade guide for index coverage and operator checks.

  On success, `:scanned` counts all records in scope and `:records` and
  `:properties` count changes. If evidence is missing or mismatched, the page's
  writes are refused. Each write page runs in its own transaction. Earlier
  pages can already be committed and a lost commit response can leave that
  page's outcome unknown. The operation returns value-free reason atoms.
  Repeat with the same snapshot to resume safely. Run outside a transaction.
  """
  @spec run(Ash.Resource.t(), [atom()], keyword()) :: {:ok, counts()} | {:error, reason()}
  def run(resource, fields, opts) do
    with {:ok, settings} <- settings(opts),
         :ok <- validate_resource(resource),
         :ok <- outside_transaction(),
         {:ok, edge} <- resolve_edge(resource, settings.edge),
         {:ok, attributes} <- attributes(resource, edge, fields),
         {:ok, pattern} <- match_pattern(resource, edge) do
      strategy = ResourceInfo.multitenancy_strategy(resource)
      meta = %{resource: resource, multitenancy: strategy, batch_size: settings.batch_size}

      Telemetry.span(:stored_value_backfill, meta, fn ->
        result = migrate(resource, strategy, settings, edge, pattern, attributes)
        {result, %{result: Telemetry.result_tag(result)}}
      end)
    end
  end

  @doc false
  def validate_context(context) when is_map(context), do: {:ok, context}
  def validate_context(_context), do: {:error, "context must be a map"}

  defp settings(opts) do
    with true <- Keyword.keyword?(opts),
         {:ok, opts} <- Spark.Options.validate(opts, @options) do
      {:ok, Map.new(opts)}
    else
      {:error, %{key: :source}} -> {:error, :source_required}
      _ -> {:error, :invalid_options}
    end
  end

  defp validate_resource(resource) when is_atom(resource) do
    if ResourceInfo.resource?(resource) and ResourceInfo.data_layer(resource) == DataLayer,
      do: :ok,
      else: {:error, :invalid_resource}
  end

  defp validate_resource(_), do: {:error, :invalid_resource}

  defp outside_transaction do
    if Transaction.in_transaction?(), do: {:error, :active_transaction}, else: :ok
  end

  defp resolve_edge(_resource, nil), do: {:ok, nil}

  defp resolve_edge(resource, name) do
    case Enum.find(Info.edges(resource), &(&1.name == name)) do
      nil -> {:error, :invalid_attribute}
      edge -> {:ok, edge}
    end
  end

  defp attributes(resource, nil, fields) do
    props = Info.attribute_map(resource)
    types = Info.attribute_types(resource)
    discriminator = ResourceInfo.multitenancy_attribute(resource)

    select_fields(fields, fn field ->
      with true <- field != discriminator,
           {:ok, prop} <- Map.fetch(props, field) do
        {:ok, prop, Map.fetch!(types, field)}
      end
    end)
  end

  defp attributes(resource, %Edge{} = edge, fields) do
    declared = Edge.property_names(edge)
    actions = Edge.actions(resource, edge.name)

    select_fields(fields, fn field ->
      with true <- field in declared,
           {:ok, spec} <- decimal_edge_spec(edge, actions, field) do
        {:ok, field, spec}
      end
    end)
  end

  defp decimal_edge_spec(edge, actions, field) do
    specs =
      for {change, action} <- actions,
          change == CreateEdge or field in edge.identity,
          %{name: ^field, type: type, constraints: constraints} <- action.arguments do
        {type, constraints}
      end

    declared =
      case List.keyfind(edge.properties, field, 0) do
        {^field, type} -> {type, []}
        nil -> nil
      end

    select_decimal_spec(List.wrap(declared) ++ specs)
  end

  defp select_decimal_spec([]), do: :error

  defp select_decimal_spec([spec | _] = types) do
    decimal? =
      Enum.all?(types, fn {type, constraints} -> Cast.decimal_storage?(type, constraints) end)

    if decimal?, do: {:ok, spec}, else: :error
  end

  defp select_fields([_ | _] = fields, lookup) do
    fields
    |> Enum.uniq()
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {field, index}, {:ok, acc} ->
      case lookup.(field) do
        {:ok, prop, spec} ->
          attribute = {field, Identifier.validate!(prop), "value#{index}", spec}
          {:cont, {:ok, [attribute | acc]}}

        _ ->
          {:halt, {:error, :invalid_attribute}}
      end
    end)
  rescue
    _ -> {:error, :invalid_attribute}
  end

  defp select_fields(_fields, _lookup), do: {:error, :invalid_attribute}

  defp match_pattern(resource, edge) do
    source = Identifier.validate!(Info.label(resource))
    {:ok, target_pattern(source, edge)}
  rescue
    _ -> {:error, :invalid_resource}
  end

  defp target_pattern(source, nil), do: "(n:#{source})"

  defp target_pattern(source, %Edge{} = edge) do
    label = Identifier.validate!(edge.label)
    dest = Identifier.validate!(Info.label(edge.destination))

    if edge.direction == :incoming do
      "(a:#{source})<-[n:#{label}]-(b:#{dest})"
    else
      "(a:#{source})-[n:#{label}]->(b:#{dest})"
    end
  end

  defp migrate(resource, strategy, settings, edge, pattern, attributes) do
    label = if edge, do: edge.label, else: Info.label(resource)

    with {:ok, conn, filter, params} <- route(resource, strategy, settings, edge),
         :ok <- preflight_unique_indexes(conn, to_string(label), attributes, settings.batch_size) do
      projection =
        Enum.map_join(attributes, ", ", fn {_, prop, key, _} -> "n.#{prop} AS #{key}" end)

      selection =
        "MATCH #{pattern} WHERE #{filter}($after IS NULL OR elementId(n) > $after) " <>
          "RETURN elementId(n) AS rid, #{projection} ORDER BY rid LIMIT $batch_size"

      update =
        "UNWIND $rows AS r MATCH #{pattern} WHERE #{filter}elementId(n) = r.rid " <>
          "SET n += r.props RETURN count(*) AS changed"

      scan(conn, {selection, update, params}, attributes, settings, nil, @empty_counts)
    end
  end

  defp preflight_unique_indexes(conn, label, attributes, batch_size) do
    decimals = for {_, prop, _, spec} <- attributes, decimal_spec?(spec), do: prop
    preflight_decimal_indexes(conn, label, decimals, batch_size)
  end

  defp preflight_decimal_indexes(_conn, _label, [], _batch_size), do: :ok

  defp preflight_decimal_indexes(conn, label, decimals, batch_size) do
    case Schema.indexes(conn, type: label) do
      {:ok, indexes} when is_list(indexes) ->
        Enum.reduce_while(indexes, :ok, fn index, :ok ->
          preflight_index_step(conn, label, index, decimals, batch_size)
        end)

      {:ok, _} ->
        {:error, :invalid_response}

      {:error, _} ->
        {:error, :read_failed}
    end
  end

  defp preflight_index_step(conn, label, index, decimals, batch_size) do
    with %{
           "typeName" => ^label,
           "name" => name,
           "unique" => true,
           "automatic" => true,
           "valid" => true,
           "indexType" => "LSM_TREE",
           "properties" => properties,
           "keyTypes" => key_types
         }
         when is_list(properties) and is_list(key_types) and not is_map_key(index, "fileId") <-
           index,
         fields = List.flatten(properties),
         true <- length(fields) == length(key_types),
         members = Enum.map(fields, &(&1 in decimals)),
         true <- Enum.any?(members),
         true <- Enum.all?(key_types, &(&1 in @preflight_key_types)),
         true <- valid_index_name?(name, label, fields) do
      # Read the native index entries to include every bucket and honor the
      # index's null policy without using the write route's tenant/edge filters.
      statement = "SELECT key AS indexed_key FROM INDEX:`#{name}` SKIP :offset LIMIT :limit"

      case check_index_keys(conn, statement, members, batch_size) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    else
      _ -> {:cont, :ok}
    end
  end

  defp valid_index_name?(name, label, fields) do
    Identifier.valid?(name) or
      (Enum.all?(fields, &(&1 in ["@out", "@in"] or Identifier.valid?(&1))) and
         name == label <> "[" <> Enum.join(fields, ",") <> "]")
  end

  defp check_index_keys(conn, statement, members, batch_size) do
    # OTP spills sorted runs to temporary storage as needed and removes them
    # when the sort exits. Only per-run keyed digests can reach those files.
    secret = :crypto.strong_rand_bytes(32)
    input = index_key_input(conn, statement, members, batch_size, secret, 0)

    case :file_sorter.sort(input, index_key_output(nil),
           format: :binary,
           tmpdir: String.to_charlist(System.tmp_dir!())
         ) do
      :ok ->
        :ok

      {:error, reason}
      when reason in [:collision, :invalid_response, :invalid_value, :read_failed] ->
        {:error, reason}

      _ ->
        {:error, :preflight_failed}
    end
  rescue
    _ -> {:error, :preflight_failed}
  end

  defp index_key_input(conn, statement, members, batch_size, secret, offset) do
    fn
      :close -> :ok
      :read -> read_index_key_page(conn, statement, members, batch_size, secret, offset)
    end
  end

  defp read_index_key_page(conn, statement, members, batch_size, secret, offset) do
    params = %{"offset" => offset, "limit" => batch_size}

    case Arcadic.query(conn, statement, params, language: "sql") do
      {:ok, []} ->
        :end_of_input

      {:ok, rows} when is_list(rows) and length(rows) <= batch_size ->
        with {:ok, keys} <- index_key_digests(rows, members, secret) do
          next =
            index_key_input(conn, statement, members, batch_size, secret, offset + length(rows))

          {keys, next}
        end

      {:ok, _} ->
        {:error, :invalid_response}

      {:error, _} ->
        {:error, :read_failed}
    end
  end

  defp index_key_digests(rows, members, secret) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, keys} ->
      case prospective_index_key(row["indexed_key"], members) do
        {:ok, key} ->
          {:cont, {:ok, prepend_index_key_digest(key, keys, secret)}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp prepend_index_key_digest(key, keys, secret) do
    # An all-null tuple can repeat even in an ArcadeDB unique index.
    if Enum.all?(key, &is_nil/1) do
      keys
    else
      digest = :crypto.mac(:hmac, :sha256, secret, :erlang.term_to_binary(key))
      [digest | keys]
    end
  end

  defp index_key_output(previous) do
    fn
      :close ->
        :ok

      keys ->
        keys
        |> Enum.reduce_while(previous, fn
          key, key -> {:halt, {:error, :collision}}
          key, _previous -> {:cont, key}
        end)
        |> case do
          {:error, :collision} = error -> error
          last -> index_key_output(last)
        end
    end
  end

  @doc false
  def prospective_index_key(values, members)
      when is_list(values) and length(values) == length(members) do
    values
    |> Enum.zip(members)
    |> Enum.reduce_while({:ok, []}, fn
      {value, true}, {:ok, acc} when not is_nil(value) ->
        case canonical_index_decimal(value) do
          {:ok, key} -> {:cont, {:ok, [key | acc]}}
          :error -> {:halt, {:error, :invalid_value}}
        end

      {value, _}, {:ok, acc} ->
        value = if value === -0.0, do: 0.0, else: value
        {:cont, {:ok, [value | acc]}}
    end)
    |> case do
      {:ok, key} -> {:ok, Enum.reverse(key)}
      error -> error
    end
  end

  def prospective_index_key(_values, _members), do: {:error, :invalid_response}

  defp canonical_index_decimal(value) do
    case OrderedDecimal.decode(value) do
      {:ok, _} ->
        {:ok, value}

      :error ->
        with {:ok, decimal} <- OrderedDecimal.decode_legacy(value),
             do: {:ok, OrderedDecimal.encode(decimal)}
    end
  rescue
    ArgumentError -> :error
  end

  defp route(resource, strategy, settings, edge) do
    with :ok <- require_tenant(strategy, settings.tenant),
         changeset <- routing_changeset(resource, settings),
         :ok <- require_tenant(strategy, changeset.to_tenant),
         {:ok, source_filter, source_params} <-
           tenant_filter(resource, strategy, changeset, "n", "tenant"),
         {:ok, dest_filter, dest_params} <- edge_destination_filter(edge, settings),
         {:ok, %Arcadic.Conn{session_id: nil} = conn} <-
           DataLayer.write_conn(resource, changeset) do
      {:ok, conn, source_filter <> dest_filter, Map.merge(source_params, dest_params)}
    else
      {:ok, %Arcadic.Conn{}} ->
        {:error, :active_transaction}

      {:error, reason} when reason in [:tenant_required, :unstable_tenant_storage] ->
        {:error, reason}

      _ ->
        {:error, :invalid_route}
    end
  rescue
    _ -> {:error, :invalid_route}
  catch
    _, _ -> {:error, :invalid_route}
  end

  defp edge_destination_filter(nil, _settings), do: {:ok, "", %{}}

  defp edge_destination_filter(%Edge{destination: dest}, settings) do
    strategy = ResourceInfo.multitenancy_strategy(dest)
    changeset = routing_changeset(dest, settings)

    with :ok <- require_tenant(strategy, changeset.to_tenant) do
      tenant_filter(dest, strategy, changeset, "b", "tenant_dest")
    end
  end

  defp routing_changeset(resource, settings) do
    resource
    |> Ash.Changeset.new()
    |> Ash.Changeset.set_tenant(settings.tenant)
    |> Ash.Changeset.set_context(settings.context)
  end

  defp require_tenant(strategy, tenant) when strategy in [:attribute, :context] do
    if tenant == false or blank?(tenant), do: {:error, :tenant_required}, else: :ok
  end

  defp require_tenant(_strategy, _tenant), do: :ok

  defp tenant_filter(resource, :attribute, changeset, alias_name, param) do
    name = ResourceInfo.multitenancy_attribute(resource)
    {type, constraints} = spec = Map.fetch!(Info.attribute_types(resource), name)
    {m, f, a} = ResourceInfo.multitenancy_parse_attribute(resource)
    parsed = apply(m, f, [changeset.to_tenant | a])
    changeset = Ash.Changeset.force_change_attribute(changeset, name, parsed)
    typed = Ash.Changeset.get_attribute(changeset, name)

    # For scalar storage, 1.5.0 encoded the typed value directly. Composite
    # and binary storage had additional rules and cannot scope this migration.
    with true <- changeset.valid? and scalar_storage?(Ash.Type.storage_type(type, constraints)),
         {:ok, old} when is_binary(old) or is_number(old) or is_boolean(old) <-
           json_value(Cast.serialize_value(typed, nil)),
         false <- blank?(old),
         {:ok, new} <- json_value(Cast.serialize_value(typed, spec)),
         true <- old === new do
      property = resource |> Info.property_name(name) |> Identifier.validate!()
      field = "#{alias_name}.#{property}"
      temporal = Cast.temporal_cypher_fn(type, constraints)
      {:ok, tenant_predicate(field, temporal, param), %{param => new}}
    else
      _ -> {:error, :unstable_tenant_storage}
    end
  end

  defp tenant_filter(_resource, _strategy, _changeset, _alias_name, _param), do: {:ok, "", %{}}

  defp tenant_predicate(field, nil, param), do: "#{field} = $#{param} AND "

  defp tenant_predicate(field, temporal, param),
    do: "#{temporal}(#{field}) = #{temporal}($#{param}) AND "

  defp scalar_storage?({:array, _}), do: false
  defp scalar_storage?(storage), do: storage not in [:map, :binary, :decimal]

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(value), do: is_nil(value)

  defp scan(conn, statements, attributes, settings, cursor, counts) do
    page = fn conn -> process_page(conn, statements, attributes, settings, cursor) end

    with {:ok, last, scanned, updates} <- run_page(conn, page, settings.dry_run?) do
      counts = add_counts(counts, scanned, updates)

      if scanned < settings.batch_size do
        {:ok, counts}
      else
        scan(conn, statements, attributes, settings, last, counts)
      end
    end
  end

  defp run_page(conn, page, true), do: page.(conn)

  defp run_page(conn, page, false) do
    opts =
      if conn.transport == Arcadic.Transport.HTTP, do: [isolation: :repeatable_read], else: []

    result =
      Arcadic.transaction(
        conn,
        fn tx ->
          case page.(tx) do
            {:error, reason} -> Arcadic.rollback(tx, {__MODULE__, reason})
            result -> result
          end
        end,
        opts
      )

    case result do
      {:ok, page_result} -> page_result
      {:error, {__MODULE__, reason}} -> {:error, reason}
      {:error, %Arcadic.Error{reason: :concurrent_modification}} -> {:error, :write_conflict}
      {:error, _} -> {:error, :transaction_failed}
    end
  rescue
    _ -> {:error, :transaction_failed}
  end

  defp process_page(conn, {selection, update, params}, attributes, settings, cursor) do
    batch_size = settings.batch_size
    read_params = Map.merge(params, %{"after" => cursor, "batch_size" => batch_size})

    with {:ok, rows} <- read_page(conn, selection, read_params, batch_size),
         {:ok, last, updates} <- plan_page(rows, attributes, settings.source, cursor),
         :ok <- write_page(conn, update, params, updates, settings.dry_run?) do
      {:ok, last, length(rows), updates}
    end
  end

  defp read_page(conn, statement, params, batch_size) do
    case DataLayer.query_rows(conn, statement, params) do
      {:ok, rows} when is_list(rows) and length(rows) <= batch_size -> {:ok, rows}
      {:ok, _} -> {:error, :invalid_response}
      {:error, _} -> {:error, :read_failed}
    end
  end

  defp plan_page(rows, attributes, source, cursor) do
    Enum.reduce_while(rows, {:ok, cursor, []}, fn row, {:ok, previous_rid, updates} ->
      case plan_row(row, attributes, source, previous_rid) do
        {:ok, rid, %{"props" => props} = patch} when map_size(props) > 0 ->
          {:cont, {:ok, rid, [patch | updates]}}

        {:ok, rid, _patch} ->
          {:cont, {:ok, rid, updates}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp plan_row(%{"rid" => rid} = row, attributes, source, cursor)
       when is_binary(rid) and (is_nil(cursor) or rid > cursor) do
    result =
      Enum.reduce_while(attributes, {:ok, %{}}, fn {field, prop, key, spec}, {:ok, props} ->
        case convert_property(Map.get(row, key), spec, source, rid, field) do
          :unchanged -> {:cont, {:ok, props}}
          {:ok, new} -> {:cont, {:ok, Map.put(props, prop, new)}}
          {:error, _} = error -> {:halt, error}
        end
      end)

    with {:ok, props} <- result do
      {:ok, rid, %{"rid" => rid, "props" => props}}
    end
  end

  defp plan_row(_row, _attributes, _source, _cursor), do: {:error, :invalid_response}

  defp convert_property(nil, _spec, _source, _rid, _field), do: :unchanged

  defp convert_property(current, spec, source, rid, field) do
    convert(current, spec, source.(rid, field))
  rescue
    _ -> {:error, :source_failed}
  catch
    _, _ -> {:error, :source_failed}
  end

  @doc false
  @spec convert(term(), {Ash.Type.t(), keyword()} | Ash.Type.t(), evidence()) ::
          :unchanged | {:ok, term()} | {:error, reason()}
  def convert(nil, _spec, _evidence), do: :unchanged
  def convert(_current, _spec, :unknown), do: {:error, :source_required}

  def convert(current, spec, {:legacy, before}) do
    cond do
      decimal_spec?(spec) ->
        case OrderedDecimal.decode_legacy(before) do
          {:ok, value} -> convert(current, spec, {:ok, before, value})
          :error -> {:error, :invalid_value}
        end

      legacy_value?(before, declared_type(spec)) ->
        convert(current, spec, {:ok, before, before})

      true ->
        {:error, :source_required}
    end
  end

  def convert(current, spec, {:ok, before, value}) do
    with {:ok, new} when not is_nil(new) <- json_value(Cast.serialize_value(value, spec)),
         :ok <- validate_evidence(before, spec, new),
         loaded <- Cast.load_value(new, spec),
         {:ok, ^new} <- json_value(Cast.serialize_value(loaded, spec)) do
      cond do
        current === new -> :unchanged
        current === before -> {:ok, new}
        true -> {:error, :source_mismatch}
      end
    else
      _ -> {:error, :invalid_value}
    end
  rescue
    _ -> {:error, :invalid_value}
  end

  def convert(_current, _spec, _evidence), do: {:error, :source_failed}

  defp validate_evidence(before, spec, new) do
    if decimal_spec?(spec) do
      with {:ok, value} <- OrderedDecimal.decode_legacy(before),
           ^new <- OrderedDecimal.encode(value) do
        :ok
      else
        _ -> :error
      end
    else
      :ok
    end
  end

  defp decimal_spec?({type, constraints}) when is_list(constraints),
    do: Cast.decimal_storage?(type, constraints)

  defp decimal_spec?(type), do: Cast.decimal_storage?(type, [])

  defp declared_type({type, constraints}) when is_list(constraints), do: Ash.Type.get_type(type)
  defp declared_type(type), do: Ash.Type.get_type(type)

  defp legacy_value?(nil, _type), do: true

  defp legacy_value?(value, Ash.Type.Term), do: is_number(value) or is_boolean(value)

  defp legacy_value?(values, {:array, type}) when is_list(values),
    do: Enum.all?(values, &legacy_array_element?(&1, type))

  defp legacy_value?(_value, _type), do: false

  defp legacy_array_element?(value, type)
       when type in [Ash.Type.Binary, Ash.Type.UrlEncodedBinary] do
    is_nil(value) or is_binary(value)
  end

  defp legacy_array_element?(value, type), do: legacy_value?(value, type)

  defp json_value(value) do
    with {:ok, json} <- Jason.encode(value), do: Jason.decode(json)
  end

  defp write_page(_conn, _statement, _params, _updates, true), do: :ok
  defp write_page(_conn, _statement, _params, [], false), do: :ok

  defp write_page(conn, statement, params, updates, false) do
    expected = length(updates)

    case DataLayer.write_command(conn, statement, Map.put(params, "rows", updates)) do
      {:ok, [%{"changed" => ^expected}]} ->
        :ok

      {:ok, [%{"changed" => changed}]} when is_integer(changed) and changed < expected ->
        {:error, :write_conflict}

      {:ok, _} ->
        {:error, :invalid_response}

      {:error, %Arcadic.Error{reason: :concurrent_modification}} ->
        {:error, :write_conflict}

      {:error, _} ->
        {:error, :write_failed}
    end
  end

  defp add_counts(counts, scanned, updates) do
    changes = Enum.sum_by(updates, &map_size(&1["props"]))

    %{
      scanned: counts.scanned + scanned,
      records: counts.records + length(updates),
      properties: counts.properties + changes
    }
  end
end

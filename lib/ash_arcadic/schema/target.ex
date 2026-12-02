# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Target do
  @moduledoc false

  alias Arcadic.Conn
  alias Arcadic.Transport.{Grpc, HTTP}
  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.DataLayer
  alias AshArcadic.DataLayer.Info
  alias AshArcadic.{Identifier, Multitenancy}

  defmodule Invalid do
    @moduledoc false
    defexception [:message]
  end

  @enforce_keys [:client, :database, :resources]
  defstruct [:client, :database, :resources]

  @type tenant :: String.t() | integer() | struct()

  @type t :: %__MODULE__{
          client: module(),
          database: String.t() | :default | :context,
          resources: [module()]
        }

  def derive(resources) do
    resources
    |> Enum.uniq()
    |> Enum.filter(&(ResourceInfo.data_layer(&1) == DataLayer))
    |> Enum.group_by(&key/1)
    |> Enum.sort()
    |> Enum.flat_map(&build/1)
  end

  def key(resource) do
    database =
      case ResourceInfo.multitenancy_strategy(resource) do
        :context -> :context
        _ -> Info.database(resource) || :default
      end

    {Info.client(resource), database}
  end

  defp build({{client, database}, resources}) do
    if database == :context and length(Enum.uniq_by(resources, &Info.tenant_database/1)) > 1 do
      invalid!("Context resources on a schema client must share one tenant database rule.")
    end

    case resources |> Enum.filter(&Info.migrate?/1) |> Enum.sort() do
      [] -> []
      managed -> [%__MODULE__{client: client, database: database, resources: managed}]
    end
  end

  def directory(target, root), do: Path.join(root, stream(target))

  def stream_id(target) do
    :sha256 |> :crypto.hash(stream(target)) |> Base.encode16(case: :lower)
  end

  defp stream(%__MODULE__{client: client, database: database}) do
    database_path =
      case database do
        :default -> "default"
        :context -> "tenants"
        name -> "database_" <> Identifier.validate!(name)
      end

    client_path = client |> Atom.to_string() |> Base.url_encode64(padding: false)
    Path.join(client_path, database_path)
  end

  def resolve!(targets, additions \\ %{}) do
    resolved =
      targets
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {target, number} ->
        target
        |> routes(Map.get(additions, target.client, []))
        |> Enum.with_index(1)
        |> Enum.map(fn {tenant, database} ->
          resolve_route!(target, tenant, number, database)
        end)
      end)

    ensure_distinct!(resolved)
    resolved
  end

  defp routes(%__MODULE__{client: client, database: :context}, additional) do
    Code.ensure_loaded?(client)

    inventory =
      if function_exported?(client, :all_tenants, 0), do: client.all_tenants()

    unless is_list(inventory) and Enum.all?(inventory, &valid_tenant?/1) do
      invalid!("A context schema client must return a valid all_tenants/0 inventory.")
    end

    unless Enum.all?(additional, &valid_tenant?/1) do
      invalid!("Context schema operations require a valid tenant.")
    end

    Enum.uniq(inventory ++ additional)
  rescue
    _ -> invalid!("A context schema client must return a valid all_tenants/0 inventory.")
  catch
    _, _ -> invalid!("A context schema client must return a valid all_tenants/0 inventory.")
  end

  defp routes(_target, _additional), do: [nil]

  defp valid_tenant?(tenant),
    do: is_integer(tenant) or (is_binary(tenant) and tenant != "") or is_struct(tenant)

  defp resolve_route!(target, tenant, number, database) do
    conn = admin_conn(target.client, tenant)
    database_name = database_name!(target, conn, tenant)

    %{
      target: target,
      target_number: number,
      database_number: database,
      conn: Conn.with_database(conn, database_name),
      tenant: tenant,
      owned?: owned?(target.client)
    }
  end

  defp ensure_distinct!(resolved) do
    Enum.reduce(resolved, MapSet.new(), fn route, seen ->
      keys = physical_keys(route.conn)

      if MapSet.disjoint?(seen, keys) do
        MapSet.union(seen, keys)
      else
        invalid!("Multiple schema targets resolve to the same physical database.")
      end
    end)
  end

  defp database_name!(%__MODULE__{database: :context, resources: [resource | _]}, _conn, tenant) do
    if valid_tenant?(tenant) do
      Multitenancy.database_name(resource, tenant)
    else
      invalid!("Context schema operations require a valid tenant.")
    end
  rescue
    _ -> invalid!("The schema client could not resolve a tenant database.")
  catch
    _, _ -> invalid!("The schema client could not resolve a tenant database.")
  end

  defp database_name!(target, conn, _tenant) do
    database = if target.database == :default, do: conn.database, else: target.database
    Identifier.validate!(database)
  rescue
    _ -> invalid!("Invalid shared schema database identifier.")
  end

  defp admin_conn(client, tenant) do
    route = %{tenant: tenant, context: %{schema_admin: true}}

    case route_conn(client, route) do
      %Conn{transport: transport, session_id: nil, migration_lease: nil} = conn
      when transport in [HTTP, Grpc] ->
        conn

      _ ->
        invalid!("Schema tasks require an HTTP or gRPC admin connection outside a session.")
    end
  end

  defp route_conn(client, route) do
    Code.ensure_loaded?(client)

    cond do
      function_exported?(client, :admin_conns, 1) -> client.admin_conns(route)
      function_exported?(client, :conn, 1) -> client.conn(route)
      is_nil(route.tenant) -> client.conn()
      true -> nil
    end
  rescue
    _ -> invalid!("The schema client could not supply its admin connection.")
  catch
    _, _ -> invalid!("The schema client could not supply its admin connection.")
  end

  defp owned?(client) do
    case function_exported?(client, :owned_databases?, 0) && client.owned_databases?() do
      value when is_boolean(value) -> value
      _ -> invalid!("The schema client must declare database ownership as a boolean.")
    end
  rescue
    _ -> invalid!("The schema client could not determine database ownership.")
  catch
    _, _ -> invalid!("The schema client could not determine database ownership.")
  end

  defp physical_keys(%Conn{} = conn) do
    MapSet.new([conn.base_url | conn.hosts], fn url ->
      case URI.parse(url) do
        %URI{host: host, port: port} when is_binary(host) and host != "" ->
          {host |> String.downcase() |> String.trim_trailing("."), endpoint_port(port, conn),
           conn.database}

        _ ->
          invalid!("The schema client supplied an invalid admin endpoint.")
      end
    end)
  end

  defp endpoint_port(nil, %Conn{transport: Grpc}), do: 50_051
  defp endpoint_port(port, _conn), do: port

  @spec invalid!(String.t()) :: no_return()
  defp invalid!(message), do: raise(Invalid, message: message)
end

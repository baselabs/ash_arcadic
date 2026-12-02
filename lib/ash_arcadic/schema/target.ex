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
  alias AshArcadic.Identifier

  @enforce_keys [:client, :database, :resources]
  defstruct [:client, :database, :resources]

  @type t :: %__MODULE__{
          client: module(),
          database: String.t() | :default | :context,
          resources: [module()]
        }

  def derive(resources) do
    resources
    |> Enum.uniq()
    |> Enum.filter(&(ResourceInfo.data_layer(&1) == DataLayer and Info.migrate?(&1)))
    |> Enum.group_by(&key/1)
    |> Enum.sort()
    |> Enum.map(&build/1)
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
      Mix.raise("Context resources on a schema client must share one tenant database rule.")
    end

    %__MODULE__{client: client, database: database, resources: Enum.sort(resources)}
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

  def resolve_shared!(targets) do
    if Enum.any?(targets, &(&1.database == :context)) do
      Mix.raise("Schema tasks require shared database targets.")
    end

    resolved = Enum.map(targets, &resolve!/1)
    ensure_distinct!(resolved)
    resolved
  end

  defp ensure_distinct!(resolved) do
    Enum.reduce(resolved, MapSet.new(), fn target, seen ->
      keys = physical_keys(target.conn)

      if MapSet.disjoint?(seen, keys) do
        MapSet.union(seen, keys)
      else
        Mix.raise("Multiple schema targets resolve to the same physical database.")
      end
    end)
  end

  defp resolve!(%__MODULE__{client: client, database: database} = target) do
    route = %{tenant: nil, context: %{schema_admin: true}}
    conn = admin_conn(client, route)
    database = if database == :default, do: conn.database, else: database
    validate_database!(database)

    %{target: target, conn: Conn.with_database(conn, database), owned?: owned?(client)}
  end

  defp admin_conn(client, route) do
    case route_conn(client, route) do
      %Conn{transport: transport, session_id: nil, migration_lease: nil} = conn
      when transport in [HTTP, Grpc] ->
        conn

      _ ->
        Mix.raise("Schema tasks require an HTTP or gRPC admin connection outside a session.")
    end
  end

  defp route_conn(client, route) do
    Code.ensure_loaded?(client)

    cond do
      function_exported?(client, :admin_conns, 1) -> client.admin_conns(route)
      function_exported?(client, :conn, 1) -> client.conn(route)
      true -> client.conn()
    end
  rescue
    _ -> Mix.raise("The schema client could not supply its admin connection.")
  end

  defp owned?(client) do
    function_exported?(client, :owned_databases?, 0) and client.owned_databases?() == true
  rescue
    _ -> Mix.raise("The schema client could not determine database ownership.")
  end

  defp validate_database!(database) do
    unless Identifier.valid?(database),
      do: Mix.raise("Invalid shared schema database identifier.")
  end

  defp physical_keys(%Conn{} = conn) do
    MapSet.new([conn.base_url | conn.hosts], fn url ->
      uri = URI.parse(url)
      host = uri.host || Mix.raise("The schema client supplied an invalid admin endpoint.")
      {String.downcase(host), uri.port, conn.database}
    end)
  end
end

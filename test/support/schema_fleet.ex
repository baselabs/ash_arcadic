# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Test.SchemaFleet do
  @moduledoc false

  alias Arcadic.Conn
  alias AshArcadic.DataLayer
  alias AshArcadic.Test.IntegrationClient

  defmodule Client do
    @moduledoc false
    @behaviour AshArcadic.Client

    @impl true
    def all_tenants, do: Application.fetch_env!(:ash_arcadic, :schema_fleet_tenants)

    @impl true
    def conn(%{tenant: tenant, context: %{schema_admin: true}}) when is_binary(tenant),
      do: Conn.with_database(IntegrationClient.conn(), tenant)

    @impl true
    def owned_databases?, do: true

    def tenant_database(tenant), do: String.trim_trailing(tenant, "_alias")
  end

  defmodule Article do
    @moduledoc false
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client Client
      label :FleetArticle
      tenant_database {Client, :tenant_database, []}
    end

    multitenancy do
      strategy :context
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Article
    end
  end
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.SchemaFleetTest do
  use AshArcadic.Test.IntegrationCase

  alias Arcadic.{Conn, Server}
  alias Arcadic.Schema, as: DatabaseSchema
  alias AshArcadic.{DataLayer, Schema}
  alias AshArcadic.Schema.{Codegen, Target}
  alias AshArcadic.Test.IntegrationClient

  defmodule Client do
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
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Article
    end
  end

  setup %{admin: admin} do
    prefix = "ashx_fleet_" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    tenants = Enum.map(["a", "b", "c"], &(prefix <> &1))
    Application.put_env(:ash_arcadic, :schema_fleet_tenants, Enum.take(tenants, 2))

    on_exit(fn ->
      Application.delete_env(:ash_arcadic, :schema_fleet_tenants)
      Enum.each(tenants, &drop_if_present(admin, &1))
    end)

    %{tenants: tenants}
  end

  test "release provisioning and Ash fleet operations use the same priv history", %{
    admin: admin,
    tenants: [first, second, new_tenant]
  } do
    [target] = Target.derive([Article])
    root = Application.app_dir(:ash_arcadic, "priv/arcadic_migrations")
    directory = Target.directory(target, root)
    clean_root? = not File.dir?(root)
    previous_domains = Application.fetch_env(:ash_arcadic, :ash_domains)

    on_exit(fn ->
      File.rm_rf!(directory)
      if clean_root?, do: File.rmdir!(root)
      restore_domains(previous_domains)
    end)

    Application.put_env(:ash_arcadic, :ash_domains, [Domain])
    assert [%{}] = Codegen.generate([target], root, name: "fleet")
    args = ["--domains", inspect(Domain), "--migrations-path", root]

    assert :ok = DataLayer.setup(args)
    assert article_type?(admin, first)
    assert article_type?(admin, second)
    assert {:ok, false} = Server.database_exists?(admin, new_tenant)

    assert {:ok, [%{status: :ok, database: 3, migrations: 1}]} =
             Schema.provision_tenant({:ash_arcadic, Client}, new_tenant)

    assert article_type?(admin, new_tenant)
    Application.put_env(:ash_arcadic, :schema_fleet_tenants, [first, second, new_tenant])

    assert_raise Mix.Error, "Use --to VERSION to roll back a schema fleet.", fn ->
      DataLayer.rollback(args)
    end

    assert :ok = DataLayer.rollback(args ++ ["--to", "0"])
    refute article_type?(admin, first)
    refute article_type?(admin, second)
    refute article_type?(admin, new_tenant)

    assert :ok = Server.drop_database(admin, second)

    assert {:error,
            [
              %{status: :ok, database: 1, migrations: 1},
              %{status: :failed, database: 2},
              %{status: :ok, database: 3, migrations: 1}
            ]} = Schema.migrate_all(:ash_arcadic)

    assert article_type?(admin, first)
    assert article_type?(admin, new_tenant)

    assert {:ok, [%{status: :ok, database: 2, migrations: 1}]} =
             Schema.provision_tenant({:ash_arcadic, Client}, second)

    assert :ok = DataLayer.tear_down(args)

    assert Enum.all?(
             [first, second, new_tenant],
             &match?({:ok, false}, Server.database_exists?(admin, &1))
           )
  end

  test "a tenant route colliding with a shared route refuses setup before any DDL", %{
    admin: admin,
    tenants: [first, second | _]
  } do
    [tenant] = Target.derive([Article])
    shared = %{tenant | client: IntegrationClient, database: second}

    assert_raise Target.Invalid,
                 "Multiple schema targets resolve to the same physical database.",
                 fn -> Schema.run(:create, [tenant, shared], "priv/arcadic_migrations", []) end

    assert {:ok, false} = Server.database_exists?(admin, first)
    assert {:ok, false} = Server.database_exists?(admin, second)
  end

  test "two different tenant values cannot map to one physical database", %{
    admin: admin,
    tenants: [first | _]
  } do
    Application.put_env(:ash_arcadic, :schema_fleet_tenants, [first, first <> "_alias"])
    [target] = Target.derive([Article])

    assert_raise Target.Invalid,
                 "Multiple schema targets resolve to the same physical database.",
                 fn -> Schema.run(:create, [target], "priv/arcadic_migrations", []) end

    assert {:ok, false} = Server.database_exists?(admin, first)
  end

  defp restore_domains({:ok, domains}),
    do: Application.put_env(:ash_arcadic, :ash_domains, domains)

  defp restore_domains(:error), do: Application.delete_env(:ash_arcadic, :ash_domains)

  defp drop_if_present(admin, database) do
    if Server.database_exists?(admin, database) == {:ok, true} do
      Server.drop_database!(admin, database)
    end
  end

  defp article_type?(admin, database) do
    admin
    |> Conn.with_database(database)
    |> DatabaseSchema.types!()
    |> Enum.any?(&(&1["name"] == "FleetArticle"))
  end
end

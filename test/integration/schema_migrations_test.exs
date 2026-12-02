# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.SchemaMigrationsTest do
  use AshArcadic.Test.IntegrationCase

  alias Arcadic.{Conn, Schema, Server}
  alias AshArcadic.Schema.{Codegen, Target}
  alias AshArcadic.Test.IntegrationClient

  defmodule OwnedClient do
    @behaviour AshArcadic.Client

    @impl true
    def conn(%{tenant: nil, context: %{schema_admin: true}}) do
      database = Application.fetch_env!(:ash_arcadic, :owned_migration_database)
      Conn.with_database(IntegrationClient.conn(), database)
    end

    @impl true
    def owned_databases?, do: true
  end

  defmodule Person do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client IntegrationClient
      label :MigrationPerson

      edge :link do
        label :MigrationLink
        destination __MODULE__
        properties key: :string
        identity [:key]
      end
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule PersonWithNote do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client IntegrationClient
      label :MigrationPerson

      edge :link do
        label :MigrationLink
        destination __MODULE__
        properties key: :string
        identity [:key]
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :note, :string
    end
  end

  defmodule OwnedPerson do
    use Ash.Resource, domain: nil, data_layer: AshArcadic.DataLayer

    arcade do
      client OwnedClient
      label :OwnedMigrationPerson
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule OwnedDomain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource OwnedPerson
    end
  end

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Person
    end
  end

  test "Ash callbacks migrate, rollback, set up and tear down a shared database", %{admin: conn} do
    dir =
      Path.join(System.tmp_dir!(), "ash_arcadic_migrate_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf!(dir) end)

    argv = ["--domains", inspect(Domain), "--migrations-path", dir]
    assert [%{}] = Codegen.generate(Target.derive([Person]), dir, name: "initial")
    assert [%{}] = Codegen.generate(Target.derive([PersonWithNote]), dir, name: "add_note")
    assert :ok = AshArcadic.DataLayer.migrate(argv)
    assert type?(conn, "MigrationPerson")
    assert type?(conn, "MigrationLink")

    assert Enum.any?(Schema.indexes!(conn, type: "MigrationLink"), fn index ->
             List.flatten(index["properties"]) == ["@out", "@in", "key"] and index["unique"]
           end)

    params = %{"id" => Ash.UUID.generate()}
    assert {:ok, [_]} = sql(conn, "INSERT INTO MigrationPerson SET id = :id", params)

    assert_raise Mix.Error, fn ->
      AshArcadic.DataLayer.rollback(argv ++ ["--to", "0"])
    end

    assert Enum.any?(Schema.properties!(conn, "MigrationPerson"), &(&1["name"] == "note"))
    assert {:ok, _} = sql(conn, "DELETE FROM MigrationPerson WHERE id = :id", params)

    assert :ok = AshArcadic.DataLayer.rollback(argv ++ ["--to", "0"])
    refute type?(conn, "MigrationPerson")

    assert :ok = AshArcadic.DataLayer.setup(argv)
    assert type?(conn, "MigrationPerson")

    assert :ok = AshArcadic.DataLayer.tear_down(argv)
    refute type?(conn, "MigrationPerson")
    assert {:ok, true} = Server.database_exists?(conn, conn.database)
  end

  test "setup and tear down control an explicitly owned database", %{admin: admin} do
    database = "ashx_owned_" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    Application.put_env(:ash_arcadic, :owned_migration_database, database)

    on_exit(fn ->
      Application.delete_env(:ash_arcadic, :owned_migration_database)

      if Server.database_exists?(admin, database) == {:ok, true} do
        Server.drop_database!(admin, database)
      end
    end)

    dir = Path.join(System.tmp_dir!(), database)
    on_exit(fn -> File.rm_rf!(dir) end)
    argv = ["--domains", inspect(OwnedDomain), "--migrations-path", dir]

    assert [%{}] = Codegen.generate(Target.derive([OwnedPerson]), dir, name: "initial")
    assert :ok = AshArcadic.DataLayer.setup(argv)
    assert type?(Conn.with_database(admin, database), "OwnedMigrationPerson")
    assert :ok = AshArcadic.DataLayer.tear_down(argv)
    assert {:ok, false} = Server.database_exists?(admin, database)
  end

  test "an explicit and a default target cannot resolve to the same database", %{admin: admin} do
    [default] = Target.derive([Person])
    explicit = %{default | database: admin.database}

    assert_raise Mix.Error,
                 "Multiple schema targets resolve to the same physical database.",
                 fn ->
                   Target.resolve_shared!([default, explicit])
                 end
  end

  defp sql(conn, statement, params), do: Arcadic.command(conn, statement, params, language: "sql")

  defp type?(conn, name), do: Enum.any?(Schema.types!(conn), &(&1["name"] == name))
end

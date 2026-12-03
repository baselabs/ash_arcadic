# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.SchemaMigrationsTest do
  use AshArcadic.Test.IntegrationCase

  import ExUnit.CaptureIO

  alias Arcadic.{Conn, Schema, Server}
  alias AshArcadic.Cast
  alias AshArcadic.DataLayer
  alias AshArcadic.Schema.{Codegen, Migration, Target}
  alias AshArcadic.Test.IntegrationClient
  alias Mix.Tasks.AshArcadic.Verify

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

  defmodule OtherOwnedClient do
    @behaviour AshArcadic.Client

    @impl true
    def conn do
      database = Application.fetch_env!(:ash_arcadic, :other_owned_migration_database)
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

  defmodule OtherOwnedPerson do
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client OtherOwnedClient
      label :OtherMigrationPerson
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule UnmanagedPerson do
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client OwnedClient
      label :UnmanagedMigrationPerson
      migrate? false
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule MixedDomain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource OtherOwnedPerson
      resource UnmanagedPerson
    end
  end

  defmodule OwnedFleetDomain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource OwnedPerson
      resource OtherOwnedPerson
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

  test "decimal format preflight checks every stored vertex and edge string without rebuilding indexes",
       %{admin: conn} do
    for statement <- [
          "CREATE VERTEX TYPE DecimalMigrationVertex",
          "CREATE EDGE TYPE DecimalMigrationEdge",
          "CREATE PROPERTY DecimalMigrationVertex.amount STRING",
          "CREATE PROPERTY DecimalMigrationEdge.weight STRING",
          "CREATE INDEX ON DecimalMigrationVertex (amount) UNIQUE"
        ] do
      assert {:ok, _} = sql(conn, statement, %{})
    end

    fields = [{"DecimalMigrationVertex", "amount"}, {"DecimalMigrationEdge", "weight"}]
    assert :ok = Migration.ordered_decimals(conn, fields)

    for {scope, spelling} <- [{"one", "1.0"}, {"two", "1.00"}] do
      assert {:ok, _} =
               sql(
                 conn,
                 "INSERT INTO DecimalMigrationVertex SET scope = :scope, amount = :amount",
                 %{
                   "scope" => scope,
                   "amount" => spelling
                 }
               )
    end

    key = Cast.serialize_value(Decimal.new(1), :decimal)
    update = "UPDATE DecimalMigrationVertex SET amount = :amount WHERE scope = :scope"
    assert {:error, :invalid_decimal_encoding} = Migration.ordered_decimals(conn, fields)
    assert {:ok, _} = sql(conn, update, %{"amount" => key, "scope" => "one"})

    # This is a global index. A tenant-by-tenant rewrite must detect the same
    # prospective key on the other tenant before applying its update.
    assert {:error, _} = sql(conn, update, %{"amount" => key, "scope" => "two"})
    assert {:error, :invalid_decimal_encoding} = Migration.ordered_decimals(conn, fields)

    other = Cast.serialize_value(Decimal.new(2), :decimal)
    assert {:ok, _} = sql(conn, update, %{"amount" => other, "scope" => "two"})

    indexes = Schema.indexes!(conn, type: "DecimalMigrationVertex")

    Arcadic.command!(
      conn,
      "MATCH (a:DecimalMigrationVertex {scope: 'one'}), " <>
        "(b:DecimalMigrationVertex {scope: 'two'}) " <>
        "CREATE (a)-[:DecimalMigrationEdge {weight: '1.0'}]->(b)"
    )

    assert {:error, :invalid_decimal_encoding} = Migration.ordered_decimals(conn, fields)

    Arcadic.command!(
      conn,
      "MATCH ()-[e:DecimalMigrationEdge]->() SET e.weight = $key",
      %{"key" => key}
    )

    assert :ok = Migration.ordered_decimals(conn, fields)
    assert indexes == Schema.indexes!(conn, type: "DecimalMigrationVertex")
  end

  test "--target selects rollback and drop, and unmanaged schema blocks owned drop", %{
    admin: admin
  } do
    first = owned_database(admin, :other_owned_migration_database)
    second = owned_database(admin, :owned_migration_database)
    [target_one, target_two] = targets = Target.derive([OtherOwnedPerson, OwnedPerson])
    assert target_one.client == OtherOwnedClient
    assert target_two.client == OwnedClient

    root = history_root(second)
    assert [_, _] = Codegen.generate(targets, root, name: "initial")
    args = ["--domains", inspect(OwnedFleetDomain), "--migrations-path", root]
    assert :ok = DataLayer.setup(args)

    selected = args ++ ["--target", "2"]
    assert :ok = DataLayer.rollback(selected ++ ["--to", "0"])
    assert type?(Conn.with_database(admin, first), "OtherMigrationPerson")
    refute type?(Conn.with_database(admin, second), "OwnedMigrationPerson")

    assert :ok = DataLayer.tear_down(selected)
    assert {:ok, true} = Server.database_exists?(admin, first)
    assert {:ok, false} = Server.database_exists?(admin, second)

    Application.put_env(:ash_arcadic, :owned_migration_database, first)
    conn = Conn.with_database(admin, first)
    args = ["--domains", inspect(MixedDomain), "--migrations-path", root]
    assert {:ok, _} = sql(conn, "CREATE VERTEX TYPE UnmanagedMigrationPerson", %{})
    assert {:ok, _} = sql(conn, "CREATE PROPERTY UnmanagedMigrationPerson.note STRING", %{})
    assert {:ok, _} = sql(conn, "CREATE INDEX ON UnmanagedMigrationPerson (note) NOTUNIQUE", %{})
    assert :ok = Verify.run(args)

    output =
      capture_io(:stderr, fn ->
        assert_raise Mix.Error, fn -> DataLayer.tear_down(args) end
      end)

    assert output =~ "with code unmanaged_schema_resources."
    assert type?(conn, "UnmanagedMigrationPerson")
    assert type?(conn, "OtherMigrationPerson")
  end

  test "an explicit and a default target cannot resolve to the same database", %{admin: admin} do
    [default] = Target.derive([Person])
    explicit = %{default | database: admin.database}

    assert_raise Target.Invalid,
                 "Multiple schema targets resolve to the same physical database.",
                 fn ->
                   Target.resolve!([default, explicit])
                 end
  end

  defp owned_database(admin, key) do
    database = "ashx_owned_" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    Application.put_env(:ash_arcadic, key, database)

    on_exit(fn ->
      Application.delete_env(:ash_arcadic, key)

      if Server.database_exists?(admin, database) == {:ok, true} do
        Server.drop_database!(admin, database)
      end
    end)

    database
  end

  defp history_root(database) do
    root = Path.join(System.tmp_dir!(), database)
    on_exit(fn -> File.rm_rf!(root) end)
    root
  end

  defp sql(conn, statement, params), do: Arcadic.command(conn, statement, params, language: "sql")

  defp type?(conn, name), do: Enum.any?(Schema.types!(conn), &(&1["name"] == name))
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.SchemaAdoptionTest do
  use AshArcadic.Test.IntegrationCase

  import ExUnit.CaptureIO

  alias Arcadic.{Conn, MigrationSource, Migrator, Server}
  alias Ash.Error.Changes.InvalidChanges
  alias AshArcadic.DataLayer
  alias AshArcadic.Schema.{Codegen, Target}
  alias AshArcadic.Test.{IntegrationClient, SchemaHistory}
  alias Mix.Tasks.AshArcadic.{Baseline, Verify}

  defmodule Client do
    @behaviour AshArcadic.Client

    @impl true
    defdelegate conn(), to: IntegrationClient
  end

  defmodule Article do
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client Client
      label :AdoptionArticle
      external_objects ["ManualGraph", "AdoptionArticle.extra", "AdoptionArticle[extra]"]
      full_text_index :search, properties: [:title]
    end

    attributes do
      uuid_primary_key :id
      attribute :org_id, :string, allow_nil?: false
      attribute :title, :string
      attribute :note, :string
    end

    multitenancy do
      strategy :attribute
      attribute :org_id
    end
  end

  defmodule NewArticle do
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client Client
      label :AdoptionArticle
      full_text_index :search, properties: [:title]
    end

    attributes do
      uuid_primary_key :id
      attribute :org_id, :string, allow_nil?: false
      attribute :title, :string
      attribute :note, :integer
    end

    multitenancy do
      strategy :attribute
      attribute :org_id
    end
  end

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Article
    end
  end

  defmodule OwnedClient do
    @behaviour AshArcadic.Client

    @impl true
    def conn do
      database = Application.fetch_env!(:ash_arcadic, :owned_adoption_database)
      Conn.with_database(IntegrationClient.conn(), database)
    end

    @impl true
    def owned_databases?, do: true
  end

  defmodule OwnedArticle do
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client OwnedClient
      label :AdoptedOwnedArticle
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule OwnedArticleWithNote do
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client OwnedClient
      label :AdoptedOwnedArticle
    end

    attributes do
      uuid_primary_key :id
      attribute :note, :string
    end
  end

  defmodule OwnedDomain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource OwnedArticle
    end
  end

  test "unique indexes with NULL_STRATEGY SKIP exempt only all-null keys", %{admin: conn} do
    on_exit(fn ->
      sql!(conn, "DELETE FROM IdentityNullProbe")
      sql!(conn, "DROP TYPE IdentityNullProbe IF EXISTS")
    end)

    sql!(conn, "CREATE VERTEX TYPE IdentityNullProbe")
    sql!(conn, "CREATE PROPERTY IdentityNullProbe.first_key STRING")
    sql!(conn, "CREATE PROPERTY IdentityNullProbe.second_key STRING")
    sql!(conn, "CREATE PROPERTY IdentityNullProbe.single_key STRING")

    sql!(
      conn,
      "CREATE INDEX ON IdentityNullProbe (first_key, second_key) UNIQUE NULL_STRATEGY SKIP"
    )

    sql!(conn, "CREATE INDEX ON IdentityNullProbe (single_key) UNIQUE NULL_STRATEGY SKIP")

    sql!(conn, "INSERT INTO IdentityNullProbe SET first_key = NULL, single_key = NULL")
    sql!(conn, "INSERT INTO IdentityNullProbe SET first_key = NULL, single_key = NULL")

    for statement <- [
          "INSERT INTO IdentityNullProbe SET first_key = :key",
          "INSERT INTO IdentityNullProbe SET second_key = :key",
          "INSERT INTO IdentityNullProbe SET single_key = :key"
        ] do
      params = %{"key" => "present"}
      sql!(conn, statement, params)

      assert {:error, %Arcadic.Error{reason: :duplicate_key}} =
               Arcadic.command(conn, statement, params, language: "sql")
    end
  end

  test "adoption checks live schema and assertions under the lease", %{admin: conn} do
    [target] = Target.derive([Article])

    root =
      Path.join(System.tmp_dir!(), "ash_arcadic_baseline_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf!(root) end)
    args = ["--domains", inspect(Domain), "--migrations-path", root]
    settings = ["--assert-setting", "AdoptionArticle[title]:analyzer"]
    namespace = [namespace: "ash_arcadic_" <> Target.stream_id(target)]

    migrations = seed_schema(conn, target, root)
    first = args ++ ["--version", "1"]

    assert_mix_failure(:unobservable_setting, fn -> Baseline.run(first) end)
    assert {:ok, [{1, :down}, {2, :down}]} = Migrator.status(conn, migrations, namespace)

    add_external_objects(conn)
    sql!(conn, "ALTER PROPERTY AdoptionArticle.title READONLY true")
    assert_mix_failure(:schema_drift, fn -> Baseline.run(first ++ settings) end)
    assert {:ok, [{1, :down}, {2, :down}]} = Migrator.status(conn, migrations, namespace)
    sql!(conn, "ALTER PROPERTY AdoptionArticle.title READONLY false")

    assert :ok = Baseline.run(first ++ settings)
    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(conn, migrations, namespace)

    assert_mix_failure(:schema_drift, fn -> Verify.run(args) end)
    sql!(conn, "DROP PROPERTY AdoptionArticle.note")
    sql!(conn, "CREATE PROPERTY AdoptionArticle.note LONG")
    assert :ok = Verify.run(args)

    second = args ++ ["--version", "2"] ++ settings
    assert_mix_failure(:migration_assertion_required, fn -> Baseline.run(second) end)
    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(conn, migrations, namespace)

    assert :ok = Baseline.run(second ++ ["--assert-applied", "2"])
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(conn, migrations, namespace)
  end

  test "the PK replacement refuses existing cross-tenant duplicates and reverses cleanly", %{
    admin: admin
  } do
    conn = create_test_database(admin, :schema_history_database)
    [target] = Target.derive([SchemaHistory.Entry])
    root = Path.join(System.tmp_dir!(), "ash_arcadic_pk_#{conn.database}")
    on_exit(fn -> File.rm_rf!(root) end)
    args = ["--domains", inspect(SchemaHistory.Domain), "--migrations-path", root]

    SchemaHistory.write_legacy_history!(target, root)
    assert [%{}] = Codegen.generate([target], root, name: "primary_keys")
    assert {:ok, [initial, replacement]} = MigrationSource.load(Target.directory(target, root))
    assert :ok = initial.up(conn)

    series = "private-series"
    insert_entry(series, 1, "source-tenant", :upsert)
    insert_entry(series, 1, "duplicate-tenant")
    insert_entry(series, 2, "duplicate-tenant")

    output = capture_io(fn -> assert :ok = Baseline.run(args ++ ["--version", "1"]) end)
    assert output =~ "cross-tenant duplicate primary keys on SchemaEntry"
    refute output =~ series

    legacy = [
      "SchemaEntry[org_key,series,entry_number]",
      "SchemaEntry[org_key]",
      "SchemaEntry[title,org_key]"
    ]

    assert entry_index_names(conn) == legacy

    output = assert_mix_failure(:duplicate_index_keys, fn -> DataLayer.migrate(args) end)
    assert output =~ "duplicate index keys on type SchemaEntry"
    refute output =~ series
    refute output =~ "duplicate-tenant"
    assert entry_index_names(conn) == legacy

    sql!(
      conn,
      "DELETE FROM SchemaEntry WHERE series = :series AND entry_number = :sequence AND org_key = :tenant",
      %{"series" => series, "sequence" => 1, "tenant" => "duplicate-tenant"}
    )

    assert :ok = DataLayer.migrate(args)

    assert entry_index_names(conn) == [
             "SchemaEntry[org_key]",
             "SchemaEntry[series,entry_number]",
             "SchemaEntry[title,org_key]"
           ]

    assert :ok = replacement.up(conn)
    assert :ok = DataLayer.rollback(args ++ ["--to", "1"])
    assert entry_index_names(conn) == legacy
    insert_entry(series, 1, "duplicate-tenant")
  end

  test "the generated identity index removal permits missing keys and passes schema adoption", %{
    admin: admin
  } do
    conn = create_test_database(admin, :schema_history_database)
    [target] = Target.derive([SchemaHistory.NullableEntry])
    root = Path.join(System.tmp_dir!(), "ash_arcadic_identity_nulls_#{conn.database}")
    on_exit(fn -> File.rm_rf!(root) end)
    args = ["--domains", inspect(SchemaHistory.NullableDomain), "--migrations-path", root]
    namespace = [namespace: "ash_arcadic_" <> Target.stream_id(target)]

    SchemaHistory.write_legacy_identity_history!(target, root)
    assert :ok = DataLayer.migrate(args)

    assert {:ok, %{title: nil, id: first_id}} = create_nullable_entry()
    assert {:error, %Ash.Error.Invalid{errors: errors}} = create_nullable_entry()
    assert [%InvalidChanges{message: "ArcadeDB error (duplicate_key)", value: nil}] = errors

    assert [%{}] = Codegen.generate([target], root, name: "drop_nullable_unique_indexes")
    assert_mix_failure(:schema_drift, fn -> Verify.run(args) end)
    assert :ok = DataLayer.migrate(args)

    assert {:ok, %{title: nil, id: second_id}} = create_nullable_entry()
    refute first_id == second_id
    assert :ok = Verify.run(args)

    assert {:ok, history} = Migrator.history(conn, namespace)
    assert [%{version: 1, status: :applied}, %{version: 2, status: :applied}] = history.entries

    assert_mix_failure(:duplicate_index_keys, fn -> DataLayer.rollback(args ++ ["--to", "1"]) end)
    assert {:ok, ^history} = Migrator.history(conn, namespace)

    assert :ok = Baseline.run(args ++ ["--version", "2"])
  end

  test "the floor protects an empty adopted type from reversal and owned database drop", %{
    admin: admin
  } do
    conn = create_test_database(admin, :owned_adoption_database)
    [target] = Target.derive([OwnedArticle])
    root = Path.join(System.tmp_dir!(), "ash_arcadic_floor_#{conn.database}")
    on_exit(fn -> File.rm_rf!(root) end)

    assert [%{}] = Codegen.generate([target], root, name: "adopt_empty")
    assert [%{}] = Codegen.generate(Target.derive([OwnedArticleWithNote]), root, name: "add_note")
    assert {:ok, [initial, add_note]} = MigrationSource.load(Target.directory(target, root))
    assert :ok = initial.up(conn)

    args = ["--domains", inspect(OwnedDomain), "--migrations-path", root]
    namespace = [namespace: "ash_arcadic_" <> Target.stream_id(target)]
    assert :ok = Baseline.run(args ++ ["--version", "1"])

    assert {:ok, %{floor: 1, entries: [%{version: 1, status: :applied}]} = history} =
             Migrator.history(conn, namespace)

    assert_mix_failure(:rollback_floor, fn -> DataLayer.rollback(args ++ ["--to", "0"]) end)
    assert {:ok, ^history} = Migrator.history(conn, namespace)
    assert :ok = add_note.up(conn)
    assert :ok = Baseline.run(args ++ ["--version", "2"])

    assert {:ok,
            %{
              floor: 2,
              entries: [%{version: 1, status: :applied}, %{version: 2, status: :applied}]
            } =
              history} = Migrator.history(conn, namespace)

    assert_mix_failure(:rollback_floor, fn -> DataLayer.rollback(args ++ ["--to", "1"]) end)
    assert {:ok, ^history} = Migrator.history(conn, namespace)
    assert_mix_failure(:rollback_floor, fn -> DataLayer.tear_down(args) end)
    assert {:ok, true} = Server.database_exists?(conn, conn.database)
    assert {:ok, ^history} = Migrator.history(conn, namespace)

    assert {:ok, []} =
             Arcadic.query(conn, "SELECT FROM AdoptedOwnedArticle", %{}, language: "sql")
  end

  defp create_test_database(admin, route_key) do
    database = "ashx_adoption_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    :ok = Server.create_database!(admin, database)
    Application.put_env(:ash_arcadic, route_key, database)

    on_exit(fn ->
      Application.delete_env(:ash_arcadic, route_key)

      if Server.database_exists?(admin, database) == {:ok, true} do
        Server.drop_database!(admin, database)
      end
    end)

    Conn.with_database(admin, database)
  end

  defp seed_schema(conn, target, root) do
    assert [%{}] = Codegen.generate([target], root, name: "initial")

    assert [%{}] =
             Codegen.generate(Target.derive([NewArticle]), root,
               name: "convert_note",
               allow_data_change: true
             )

    assert {{:ok, [initial, authored] = modules}, []} =
             Code.with_diagnostics(fn -> MigrationSource.load(Target.directory(target, root)) end)

    assert :ok = initial.up(conn)
    assert {:error, :authored_data_step_required} = authored.up(conn)
    assert {:error, :authored_data_step_required} = authored.down(conn)
    modules
  end

  defp add_external_objects(conn) do
    sql!(conn, "CREATE VERTEX TYPE ManualGraph")
    sql!(conn, "CREATE PROPERTY AdoptionArticle.extra STRING")
    sql!(conn, "CREATE INDEX ON AdoptionArticle (extra) NOTUNIQUE")
  end

  defp insert_entry(series, sequence, tenant, action \\ :create) do
    attrs = %{series: series, sequence: sequence, title: "entry #{sequence}"}

    SchemaHistory.Entry
    |> Ash.Changeset.for_create(action, attrs, domain: SchemaHistory.Domain, tenant: tenant)
    |> Ash.create!()
  end

  defp create_nullable_entry do
    SchemaHistory.NullableEntry
    |> Ash.Changeset.for_create(:create, %{},
      domain: SchemaHistory.NullableDomain,
      tenant: "same-tenant"
    )
    |> Ash.create()
  end

  defp entry_index_names(conn) do
    conn
    |> Arcadic.Schema.indexes!(type: "SchemaEntry")
    |> Enum.reject(&Map.has_key?(&1, "fileId"))
    |> Enum.map(& &1["name"])
    |> Enum.sort()
  end

  defp sql!(conn, statement, params \\ %{}),
    do: assert({:ok, _} = Arcadic.command(conn, statement, params, language: "sql"))

  defp assert_mix_failure(code, callback) do
    output = capture_io(:stderr, fn -> assert_raise(Mix.Error, callback) end)
    assert output =~ "with code #{code}."
    output
  end
end

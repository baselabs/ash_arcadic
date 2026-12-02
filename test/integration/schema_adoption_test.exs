# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.SchemaAdoptionTest do
  use AshArcadic.Test.IntegrationCase

  import ExUnit.CaptureIO

  alias Arcadic.{MigrationSource, Migrator}
  alias AshArcadic.DataLayer
  alias AshArcadic.Schema.{Codegen, Target}
  alias AshArcadic.Test.IntegrationClient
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

  test "adoption checks live schema and assertions under the lease and records its floor", %{
    admin: conn
  } do
    [target] = Target.derive([Article])

    root =
      Path.join(System.tmp_dir!(), "ash_arcadic_baseline_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf!(root) end)
    args = ["--domains", inspect(Domain), "--migrations-path", root]
    settings = ["--assert-setting", "AdoptionArticle[title]:analyzer"]
    namespace = [namespace: "ash_arcadic_" <> Target.stream_id(target)]

    migrations = seed_schema(conn, target, root)
    first = args ++ ["--version", "1"]

    assert_mix_failure(fn -> Baseline.run(first) end)
    assert {:ok, [{1, :down}, {2, :down}]} = Migrator.status(conn, migrations, namespace)

    add_external_objects(conn)
    sql!(conn, "ALTER PROPERTY AdoptionArticle.title READONLY true")
    assert_mix_failure(fn -> Baseline.run(first ++ settings) end)
    assert {:ok, [{1, :down}, {2, :down}]} = Migrator.status(conn, migrations, namespace)
    sql!(conn, "ALTER PROPERTY AdoptionArticle.title READONLY false")

    id = Ash.UUID.generate()
    insert_article(conn, id, "tenant_a")
    insert_article(conn, id, "tenant_b")

    output = capture_io(fn -> assert :ok = Baseline.run(first ++ settings) end)
    assert output =~ "cross-tenant duplicate primary keys on AdoptionArticle"
    refute output =~ id
    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(conn, migrations, namespace)
    assert_mix_failure(fn -> DataLayer.rollback(args ++ ["--to", "0"]) end)

    assert_mix_failure(fn -> Verify.run(args) end)
    sql!(conn, "DROP PROPERTY AdoptionArticle.note")
    sql!(conn, "CREATE PROPERTY AdoptionArticle.note LONG")
    assert :ok = Verify.run(args)

    second = args ++ ["--version", "2"] ++ settings
    assert_mix_failure(fn -> Baseline.run(second) end)
    assert {:ok, [{1, :up}, {2, :down}]} = Migrator.status(conn, migrations, namespace)

    assert :ok = Baseline.run(second ++ ["--assert-applied", "2"])
    assert {:ok, [{1, :up}, {2, :up}]} = Migrator.status(conn, migrations, namespace)
    assert_mix_failure(fn -> DataLayer.rollback(args ++ ["--to", "1"]) end)
  end

  defp seed_schema(conn, target, root) do
    assert [%{}] = Codegen.generate([target], root, name: "initial")

    assert [%{}] =
             Codegen.generate(Target.derive([NewArticle]), root,
               name: "convert_note",
               allow_data_change: true
             )

    assert {:ok, [initial, _authored] = modules} =
             MigrationSource.load(Target.directory(target, root))

    assert :ok = initial.up(conn)
    modules
  end

  defp add_external_objects(conn) do
    sql!(conn, "CREATE VERTEX TYPE ManualGraph")
    sql!(conn, "CREATE PROPERTY AdoptionArticle.extra STRING")
    sql!(conn, "CREATE INDEX ON AdoptionArticle (extra) NOTUNIQUE")
  end

  defp insert_article(conn, id, tenant) do
    sql!(conn, "INSERT INTO AdoptionArticle SET id = :id, org_id = :tenant", %{
      "id" => id,
      "tenant" => tenant
    })
  end

  defp sql!(conn, statement, params \\ %{}),
    do: assert({:ok, _} = Arcadic.command(conn, statement, params, language: "sql"))

  defp assert_mix_failure(callback), do: assert_raise(Mix.Error, callback)
end

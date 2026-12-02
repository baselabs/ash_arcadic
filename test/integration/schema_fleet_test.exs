# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Integration.SchemaFleetTest do
  use AshArcadic.Test.IntegrationCase

  import ExUnit.CaptureIO

  alias Arcadic.{Conn, MigrationSource, Migrator, Server}
  alias Arcadic.Schema, as: DatabaseSchema
  alias Arcadic.Transport.Grpc
  alias AshArcadic.{DataLayer, Schema}
  alias AshArcadic.Schema.{Codegen, Target}
  alias AshArcadic.Test.IntegrationClient
  alias AshArcadic.Test.SchemaFleet.{Article, Client, Domain}

  defmodule BorrowedClient do
    @behaviour AshArcadic.Client

    @impl true
    defdelegate all_tenants(), to: Client

    @impl true
    def conn(%{tenant: nil}), do: IntegrationClient.conn()
    def conn(route), do: Client.conn(route)
  end

  defmodule GrpcClient do
    @behaviour AshArcadic.Client

    @impl true
    def conn do
      %{IntegrationClient.conn() | transport: Grpc}
    end

    @impl true
    def owned_databases?, do: true
  end

  defmodule BorrowedArticle do
    use Ash.Resource, domain: nil, data_layer: DataLayer

    arcade do
      client BorrowedClient
      label :BorrowedArticle
      tenant_database {Client, :tenant_database, []}
    end

    multitenancy do
      strategy :context
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defmodule BorrowedDomain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource BorrowedArticle
    end
  end

  setup_all do
    [target] = Target.derive([Article])
    root = Application.app_dir(:ash_arcadic, "priv/arcadic_migrations")
    directory = Target.directory(target, root)
    created_parents = Enum.reject([Path.dirname(directory), root], &File.dir?/1)
    previous_domains = Application.fetch_env(:ash_arcadic, :ash_domains)

    refute File.exists?(directory)

    on_exit(fn ->
      restore_domains(previous_domains)
      File.rm_rf!(directory)
      Enum.each(created_parents, &remove_empty_directory/1)
    end)

    Application.put_env(:ash_arcadic, :ash_domains, [Domain])
    assert [%{}] = Codegen.generate([target], root, name: "fleet")
    %{root: root, target: target}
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
    root: root,
    tenants: [first, second, new_tenant]
  } do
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

    assert :ok = DataLayer.tear_down(args)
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

  test "invalid added tenants keep their own diagnostic", %{target: target} do
    assert_raise Target.Invalid, "Context schema operations require a valid tenant.", fn ->
      Target.resolve!([target], %{Client => [""]})
    end
  end

  test "a new tenant colliding with an inventory route refuses provisioning", %{
    admin: admin,
    tenants: [first, second | _]
  } do
    assert {:error, :invalid_schema_target} =
             Schema.provision_tenant({:ash_arcadic, Client}, first <> "_alias")

    assert {:ok, false} = Server.database_exists?(admin, first)
    assert {:ok, false} = Server.database_exists?(admin, second)
  end

  test "two clients cannot migrate one physical database", %{admin: admin, target: target} do
    shared = %{target | client: IntegrationClient, database: admin.database}
    other = %{shared | client: BorrowedClient, database: :default}

    assert_raise Target.Invalid,
                 "Multiple schema targets resolve to the same physical database.",
                 fn -> Target.resolve!([shared, other]) end
  end

  test "owned gRPC lifecycle preflight skips the HTTP route before DDL", %{
    admin: admin,
    root: root,
    target: target,
    tenants: [first, second | _]
  } do
    Application.put_env(:ash_arcadic, :schema_fleet_tenants, [first])
    http = target
    grpc = %{target | database: second, client: GrpcClient}

    assert {:error,
            [
              %{status: :skipped, code: :schema_preflight_failed},
              %{status: :failed, code: :admin_transport_required}
            ]} = Schema.run(:create, [http, grpc], root, [])

    assert {:ok, false} = Server.database_exists?(admin, first)
    assert {:ok, false} = Server.database_exists?(admin, second)

    assert :ok = Server.create_database(admin, first)
    assert :ok = Server.create_database(admin, second)

    assert {:error, [%{status: :failed, code: :admin_transport_required}]} =
             Schema.run(:drop, [grpc], root, [])

    assert {:ok, true} = Server.database_exists?(admin, second)
  end

  test "rollback and teardown preflight every borrowed database before changing schema", %{
    admin: admin,
    tenants: [first, second | _]
  } do
    [target] = Target.derive([BorrowedArticle])
    root = Path.join(System.tmp_dir!(), first)
    on_exit(fn -> File.rm_rf!(root) end)
    args = ["--domains", inspect(BorrowedDomain), "--migrations-path", root]

    assert [%{}] = Codegen.generate([target], root, name: "borrowed")
    assert :ok = Server.create_database(admin, first)
    assert :ok = Server.create_database(admin, second)
    assert :ok = DataLayer.setup(args)

    populated = Conn.with_database(admin, second)
    params = %{"id" => Ash.UUID.generate()}

    assert {:ok, [_]} =
             Arcadic.command(populated, "INSERT INTO BorrowedArticle SET id = :id", params,
               language: "sql"
             )

    assert_fleet_refusal(fn -> DataLayer.rollback(args ++ ["--to", "0"]) end)
    assert_fleet_refusal(fn -> DataLayer.tear_down(args) end)

    namespace = [namespace: "ash_arcadic_" <> Target.stream_id(target)]
    assert {:ok, [migration]} = MigrationSource.load(Target.directory(target, root))

    for database <- [first, second] do
      conn = Conn.with_database(admin, database)
      assert Enum.any?(DatabaseSchema.types!(conn), &(&1["name"] == "BorrowedArticle"))
      assert [_ | _] = DatabaseSchema.indexes!(conn, type: "BorrowedArticle")
      assert {:ok, [{1, :up}]} = Migrator.status(conn, [migration], namespace)
    end

    assert {:ok, [%{"id" => id}]} =
             Arcadic.query(populated, "SELECT id FROM BorrowedArticle", %{}, language: "sql")

    assert id == params["id"]
  end

  test "owned fleet teardown checks every migration namespace before dropping a database", %{
    admin: admin,
    root: root,
    target: target,
    tenants: [first, second | _]
  } do
    args = ["--domains", inspect(Domain), "--migrations-path", root]
    assert :ok = DataLayer.setup(args)
    assert {:ok, [migration]} = MigrationSource.load(Target.directory(target, root))
    conn = Conn.with_database(admin, second)
    assert {:ok, 1} = Migrator.baseline(conn, [migration], 1, namespace: "other_stream")

    assert {:error,
            [
              %{status: :skipped, code: :schema_preflight_failed},
              %{status: :failed, code: :rollback_floor}
            ]} = Schema.run(:drop, [target], root, [])

    assert article_type?(admin, first)
    assert article_type?(admin, second)
  end

  test "release migration waits for a held lease and rereads pending history", %{
    admin: admin,
    root: root,
    target: target,
    tenants: [first | _]
  } do
    Application.put_env(:ash_arcadic, :schema_fleet_tenants, [first])
    restore_lock_wait_on_exit()
    assert :ok = Server.create_database(admin, first)
    conn = Conn.with_database(admin, first)
    assert {:ok, [migration]} = MigrationSource.load(Target.directory(target, root))
    holder = hold_lease_during_verification(conn, migration)
    holder_pid = holder.pid

    try do
      assert_receive {:migration_lease_held, ^holder_pid}, 10_000
      Application.put_env(:ash_arcadic, :migration_lock_wait_ms, 0)

      assert {:error, [%{status: :failed, code: :migration_locked}]} =
               Schema.migrate_all(:ash_arcadic)

      Application.put_env(:ash_arcadic, :migration_lock_wait_ms, 8_000)
      migrate = Task.async(fn -> Schema.migrate_all(:ash_arcadic) end)
      provision = Task.async(fn -> Schema.provision_tenant({:ash_arcadic, Client}, first) end)

      assert [{^migrate, nil}, {^provision, nil}] = Task.yield_many([migrate, provision], 750)
      send(holder_pid, :finish_verification)
      assert {:error, :verification_declined} = Task.await(holder, 10_000)

      assert {:ok, [%{status: :ok, migrations: first_count}]} = Task.await(migrate, 10_000)
      assert {:ok, [%{status: :ok, migrations: second_count}]} = Task.await(provision, 10_000)
      assert Enum.sort([first_count, second_count]) == [0, 1]
      assert article_type?(admin, first)
    after
      send(holder_pid, :finish_verification)
    end
  end

  test "two provisioners can race to create the same owned tenant", %{
    admin: admin,
    tenants: [_, _, new_tenant]
  } do
    handler = {__MODULE__, make_ref()}

    assert :ok =
             :telemetry.attach(
               handler,
               [:arcadic, :admin, :start],
               &__MODULE__.await_create/4,
               self()
             )

    on_exit(fn -> :telemetry.detach(handler) end)

    first = Task.async(fn -> Schema.provision_tenant({:ash_arcadic, Client}, new_tenant) end)
    second = Task.async(fn -> Schema.provision_tenant({:ash_arcadic, Client}, new_tenant) end)
    await_create_attempt(first)
    await_create_attempt(second)
    finish_provision(first, 1)
    finish_provision(second, 0)
    assert article_type?(admin, new_tenant)
  end

  @doc false
  def await_create(_event, _measurements, %{operation: :create_database}, owner) do
    send(owner, {:creating_database, self()})

    receive do
      :create_database -> :ok
    after
      20_000 -> :ok
    end
  end

  def await_create(_event, _measurements, _metadata, _owner), do: :ok

  defp await_create_attempt(%Task{pid: pid}),
    do: assert_receive({:creating_database, ^pid}, 10_000)

  defp finish_provision(task, migrations) do
    send(task.pid, :create_database)

    assert {:ok, [%{status: :ok, migrations: ^migrations}]} = Task.await(task, 10_000)
  end

  test "release migrations apply priv history in a VM without Mix", %{
    admin: admin,
    tenants: [first | _]
  } do
    assert :ok = Server.create_database(admin, first)
    build = Mix.Project.build_path()
    paths = Path.wildcard(Path.join([build, "lib", "*", "ebin"]))
    args = Enum.flat_map(paths, &["-pa", &1])

    script = """
    :ok = :code.del_paths([:mix])
    false = Code.ensure_loaded?(Mix)
    {:ok, _} = Application.ensure_all_started(:ash_arcadic)
    alias AshArcadic.Test.SchemaFleet.{Client, Domain}
    Application.put_env(:ash_arcadic, :ash_domains, [Domain])
    database = System.fetch_env!("ASH_ARCADIC_RELEASE_TEST_DATABASE")
    Application.put_env(:ash_arcadic, :integration_database, database)
    Application.put_env(:ash_arcadic, :schema_fleet_tenants, [database])
    {:ok, [%{status: :ok, migrations: 1}]} = AshArcadic.Schema.migrate_all(:ash_arcadic)
    {:ok, [%{status: :ok, migrations: 0}]} =
      AshArcadic.Schema.provision_tenant({:ash_arcadic, Client}, database)
    false = :code.is_loaded(Mix)
    """

    assert {_output, 0} =
             System.cmd("elixir", args ++ ["-e", script],
               env: [{"ASH_ARCADIC_RELEASE_TEST_DATABASE", first}],
               stderr_to_stdout: true
             )

    assert article_type?(admin, first)
  end

  defp remove_empty_directory(path) do
    case File.rmdir(path) do
      :ok -> :ok
      {:error, reason} when reason in [:enoent, :enotempty, :eexist] -> :ok
      {:error, reason} -> flunk("Could not remove a fleet fixture directory (#{reason}).")
    end
  end

  defp restore_lock_wait_on_exit do
    case Application.fetch_env(:ash_arcadic, :migration_lock_wait_ms) do
      {:ok, previous} ->
        on_exit(fn -> Application.put_env(:ash_arcadic, :migration_lock_wait_ms, previous) end)

      :error ->
        on_exit(fn -> Application.delete_env(:ash_arcadic, :migration_lock_wait_ms) end)
    end
  end

  defp assert_fleet_refusal(operation) do
    output = capture_io(:stderr, fn -> assert_raise Mix.Error, operation end)
    assert output =~ "database #1 skipped with code schema_preflight_failed."
    assert output =~ "database #2 failed with code populated_type."
  end

  defp hold_lease_during_verification(conn, migration) do
    owner = self()

    Task.async(fn ->
      Migrator.baseline(conn, [migration], migration.version(),
        verify: fn _conn -> await_verification(owner) end
      )
    end)
  end

  defp await_verification(owner) do
    send(owner, {:migration_lease_held, self()})

    receive do
      :finish_verification -> {:error, :verification_declined}
    after
      20_000 -> {:error, :verification_timed_out}
    end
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

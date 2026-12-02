# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema do
  @moduledoc """
  Runs generated ArcadeDB migrations from an application's release.

  Keep each migration and snapshot under the application's
  `priv/arcadic_migrations`. Load the application's configuration and make its
  schema client dependencies available before calling this module.
  """

  alias Arcadic.{Error, MigrationSource, Migrator, Server, TransportError}
  alias Arcadic.Migrator.{Lease, Ledger}
  alias Arcadic.Transport.HTTP
  alias Ash.Domain.Info, as: DomainInfo
  alias AshArcadic.Schema.{History, Live, Target}

  @lock_wait_ms 60_000
  @lock_retry_ms 100
  @drop_lease_ms 60_000
  @database_exists_exception "com.arcadedb.server.DatabaseAlreadyExistsException"

  @migration_failures [
    :authored_data_step_required,
    :duplicate_index_keys,
    :migration_locked,
    :populated_property,
    :populated_type,
    :required_property_has_nulls,
    :rollback_floor,
    :schema_command_failed,
    :schema_index_mismatch,
    :schema_property_mismatch,
    :schema_type_mismatch
  ]

  @typep setup_failure ::
           :application_unavailable
           | :invalid_migration_lock_wait
           | :invalid_schema_target
           | :tenant_target_not_found

  @typep operation_failure ::
           :authored_data_step_required
           | :duplicate_index_keys
           | :migration_locked
           | :populated_property
           | :populated_type
           | :required_property_has_nulls
           | :rollback_floor
           | :schema_command_failed
           | :schema_index_mismatch
           | :schema_property_mismatch
           | :schema_type_mismatch
           | :admin_transport_required
           | :baseline_version_missing
           | :invalid_setting_assertion
           | :migration_assertion_required
           | :schema_drift
           | :schema_history_invalid
           | :schema_operation_failed
           | :schema_outcome_unknown
           | :schema_preflight_failed
           | :unmanaged_schema_resources
           | :unobservable_setting

  @typedoc "A context tenant value accepted by the client's database rule."
  @type tenant :: String.t() | integer() | struct()

  @typedoc "A context migration target."
  @opaque context_target :: %{
            __struct__: module(),
            client: module(),
            database: :context,
            resources: [module(), ...],
            unmanaged_resources: [module()]
          }

  @typedoc "A schema difference or warning."
  @type detail ::
          {:missing | :unexpected | :changed, :type | :property | :index, String.t()}
          | {:unobservable, :index, String.t()}
          | {:cross_tenant_primary_keys, :type, String.t()}

  @typedoc "An outcome indexed by its target and database positions in the fleet."
  @type outcome :: %{
          target: pos_integer(),
          database: pos_integer(),
          status: :ok | :failed | :unknown | :skipped,
          migrations: non_neg_integer(),
          code: operation_failure() | nil,
          details: [detail()]
        }

  @type result :: {:ok, [outcome()]} | {:error, setup_failure() | [outcome()]}

  @doc """
  Applies pending migrations for the application's configured Ash domains.

  The application must own the migration history in its release priv directory.
  Results use numeric target and database positions to keep routing data out of reports.
  """
  @spec migrate_all(atom()) :: result()
  def migrate_all(app) when is_atom(app) do
    with {:ok, targets, root} <- release_targets(app),
         {:ok, wait} <- lock_wait() do
      run(:migrate, targets, root, lock_wait_ms: wait)
    end
  rescue
    Target.Invalid -> {:error, :invalid_schema_target}
  end

  @doc """
  Provisions one context tenant and applies the current history.

  Pass the client module, a context target, or `{app, client}` when the history and
  client are in different applications. The tenant may already be in the
  inventory. The function checks the application's inventory and shared routes
  for collisions before creating or migrating the database.
  """
  @spec provision_tenant(module() | context_target() | {atom(), module()}, tenant()) :: result()
  def provision_tenant(target_or_client, tenant) do
    with {:ok, app, client} <- tenant_application(target_or_client),
         {:ok, targets, root} <- release_targets(app),
         :ok <- ensure_tenant_target(targets, client),
         {:ok, wait} <- lock_wait() do
      routes = Target.resolve!(targets, %{client => [tenant]})

      tenant_routes =
        Enum.filter(routes, fn route ->
          route.target.client == client and route.target.database == :context and
            route.tenant === tenant
        end)

      execute(:create, tenant_routes, root, lock_wait_ms: wait)
    end
  rescue
    Target.Invalid -> {:error, :invalid_schema_target}
  end

  defp lock_wait do
    case Application.get_env(:ash_arcadic, :migration_lock_wait_ms, @lock_wait_ms) do
      wait when is_integer(wait) and wait >= 0 -> {:ok, wait}
      _ -> {:error, :invalid_migration_lock_wait}
    end
  end

  defp tenant_application(%Target{client: client, database: :context, resources: [resource | _]}),
    do: application_for(resource, client)

  defp tenant_application({app, client}) when is_atom(app) and is_atom(client),
    do: {:ok, app, client}

  defp tenant_application(client) when is_atom(client), do: application_for(client, client)
  defp tenant_application(_), do: {:error, :invalid_schema_target}

  defp application_for(module, client) do
    case :application.get_application(module) do
      {:ok, app} -> {:ok, app, client}
      :undefined -> {:error, :application_unavailable}
    end
  end

  defp ensure_tenant_target(targets, client) do
    if Enum.any?(targets, &(&1.client == client and &1.database == :context)),
      do: :ok,
      else: {:error, :tenant_target_not_found}
  end

  defp release_targets(app) do
    case Application.load(app) do
      :ok -> priv_targets(app)
      {:error, {:already_loaded, ^app}} -> priv_targets(app)
      {:error, _} -> {:error, :application_unavailable}
    end
  end

  defp priv_targets(app) do
    case :code.priv_dir(app) do
      dir when is_list(dir) ->
        domains = Application.get_env(app, :ash_domains, [])
        targets = domains |> Enum.flat_map(&DomainInfo.resources/1) |> Target.derive()
        {:ok, targets, Path.join(List.to_string(dir), "arcadic_migrations")}

      {:error, _} ->
        {:error, :application_unavailable}
    end
  end

  @doc false
  def run(operation, targets, root, opts) do
    routes = Target.resolve!(targets)
    number = opts[:target]
    selected = if number, do: Enum.filter(routes, &(&1.target_number == number)), else: routes

    selected = include_unmanaged(operation, selected, targets)
    execute(operation, selected, root, opts)
  end

  defp include_unmanaged(:drop, routes, targets) do
    if Enum.any?(routes, & &1.owned?),
      do: Target.include_unmanaged!(routes, targets),
      else: routes
  end

  defp include_unmanaged(operation, routes, targets) when operation in [:baseline, :verify],
    do: Target.include_unmanaged!(routes, targets)

  defp include_unmanaged(_operation, routes, _targets), do: routes

  defp execute(operation, routes, root, opts) do
    sources =
      routes
      |> Enum.uniq_by(& &1.target_number)
      |> Map.new(&{&1.target_number, source(&1.target, root)})

    errors =
      Map.new(routes, fn route ->
        key = {route.target_number, route.database_number}
        {key, preflight(operation, route, sources[route.target_number], opts)}
      end)

    ready? = Enum.all?(errors, fn {_key, error} -> is_nil(error) end)
    outcomes = Enum.map(routes, &dispatch(&1, operation, sources, opts, errors, ready?))

    if Enum.all?(outcomes, &(&1.status == :ok)), do: {:ok, outcomes}, else: {:error, outcomes}
  end

  defp source(target, root) do
    case History.read!(target, root) do
      [] -> {:ok, [], []}
      entries -> load_modules(target, root, entries)
    end
  rescue
    _ -> {:error, :schema_history_invalid}
  end

  defp load_modules(target, root, entries) do
    with {:ok, modules} <- MigrationSource.load(Target.directory(target, root)),
         true <- Enum.map(modules, & &1.version()) == Enum.map(entries, & &1.version) do
      {:ok, entries, modules}
    else
      _ -> {:error, :schema_history_invalid}
    end
  end

  defp preflight(_operation, _route, {:error, reason}, _opts), do: reason

  defp preflight(operation, %{owned?: true, conn: %{transport: transport}}, _source, _opts)
       when operation in [:create, :drop] and transport != HTTP,
       do: :admin_transport_required

  defp preflight(:drop, %{owned?: true} = route, _source, _opts),
    do: preflight_drop(fn -> preflight_owned_drop(route) end)

  defp preflight(:drop, route, {:ok, _, modules}, _opts),
    do: preflight_drop(fn -> preflight_reversal(route, modules) end)

  defp preflight(:baseline, _route, {:ok, entries, _}, opts) do
    unless Enum.any?(entries, &(&1.version == opts[:version])), do: :baseline_version_missing
  end

  defp preflight(_operation, _route, _source, _opts), do: nil

  defp preflight_drop(check) do
    case check.() do
      :ok -> nil
      {:error, reason} -> failure_code(reason)
    end
  rescue
    _ -> :schema_preflight_failed
  catch
    _, _ -> :schema_preflight_failed
  end

  defp preflight_owned_drop(%{target: %{unmanaged_resources: [_ | _]}}),
    do: {:error, :unmanaged_schema_resources}

  defp preflight_owned_drop(%{conn: conn} = route) do
    case Server.database_exists?(conn, conn.database) do
      {:ok, true} -> check_drop_floor(route)
      {:ok, false} -> :ok
      {:error, _} = error -> error
    end
  end

  # The Arcadic ledger reader checks the floor without creating or upgrading any schema.
  defp check_drop_floor(route) do
    with {:ok, rows} <- Ledger.read(route.conn, namespace_name(route)), do: zero_floor(rows)
  end

  defp zero_floor([%{version: 0, floor: floor} | _]) when floor > 0,
    do: {:error, :rollback_floor}

  defp zero_floor(_rows), do: :ok

  defp preflight_reversal(route, modules) do
    with {:ok, rows} <- Ledger.read(route.conn, namespace_name(route)),
         :ok <- zero_floor(rows) do
      by_version = Map.new(modules, &{&1.version(), &1})
      rows |> Enum.reverse() |> preflight_reversals(route.conn, by_version)
    end
  end

  defp preflight_reversals([], _conn, _modules), do: :ok

  defp preflight_reversals([row | rows], conn, modules) do
    with {:ok, mod} <- reversal_module(row, modules),
         :ok <- preflight_down(mod, conn) do
      preflight_reversals(rows, conn, modules)
    end
  end

  defp reversal_module(row, modules) do
    mod = Map.get(modules, row.version)

    cond do
      Ledger.started?(row) and not schema_only?(mod) -> {:error, :schema_outcome_unknown}
      is_nil(mod) -> {:error, :schema_history_invalid}
      true -> {:ok, mod}
    end
  end

  defp schema_only?(mod),
    do: function_exported?(mod, :schema_only?, 0) and mod.schema_only?() == true

  defp preflight_down(mod, conn) do
    if function_exported?(mod, :preflight_down, 1), do: mod.preflight_down(conn), else: :ok
  end

  defp dispatch(route, operation, sources, opts, errors, ready?) do
    case {ready?, errors[{route.target_number, route.database_number}]} do
      {true, nil} -> run_route(operation, route, sources[route.target_number], opts)
      {false, nil} -> outcome(route, :skipped, :schema_preflight_failed, 0, [])
      {false, :schema_outcome_unknown} -> outcome(route, :unknown, :schema_outcome_unknown, 0, [])
      {false, reason} -> outcome(route, :failed, reason, 0, [])
    end
  end

  defp run_route(operation, route, {:ok, entries, modules}, opts) do
    result = perform(operation, route, entries, modules, opts)
    report_result(route, result)
  rescue
    _ -> report_result(route, {:error, :schema_outcome_unknown})
  catch
    _, _ -> report_result(route, {:error, :schema_outcome_unknown})
  end

  defp perform(:migrate, _route, _entries, [], _opts), do: :ok

  defp perform(:migrate, route, _entries, modules, opts) do
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :lock_wait_ms, 0)
    migrate(route, modules, deadline)
  end

  defp perform(:rollback, route, _entries, modules, opts),
    do:
      Migrator.rollback(
        route.conn,
        modules,
        Keyword.take(opts, [:to, :steps]) ++ namespace(route)
      )

  defp perform(:create, route, entries, modules, opts) do
    with :ok <- ensure_database(route) do
      perform(:migrate, route, entries, modules, opts)
    end
  end

  defp perform(:drop, %{owned?: true} = route, _entries, _modules, _opts),
    do: drop_database(route)

  defp perform(:drop, route, entries, modules, _opts),
    do: perform(:rollback, route, entries, modules, to: 0)

  defp perform(:baseline, route, entries, modules, opts) do
    entry = Enum.find(entries, &(&1.version == opts[:version]))
    baseline(route, entry, modules, opts)
  end

  defp perform(:verify, _route, [], _modules, _opts), do: :ok

  defp perform(:verify, route, entries, _modules, _opts) do
    case Live.inspect_schema(route.conn, List.last(entries).schema, route.target) do
      {:ok, [], settings} -> {:ok, 0, settings}
      {:ok, changes, settings} -> {:error, {:schema_drift, changes ++ settings}}
      {:error, _} -> {:error, :schema_operation_failed}
    end
  end

  defp migrate(route, modules, deadline) do
    case Migrator.migrate(route.conn, modules, namespace(route)) do
      {:error, %Error{reason: :migration_locked}} = error ->
        retry_migration(route, modules, deadline, error)

      result ->
        result
    end
  end

  defp retry_migration(route, modules, deadline, error) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining > 0 do
      Process.sleep(min(remaining, @lock_retry_ms))
      migrate(route, modules, deadline)
    else
      error
    end
  end

  defp ensure_database(%{owned?: false}), do: :ok

  defp ensure_database(%{conn: conn}) do
    case Server.database_exists?(conn, conn.database) do
      {:ok, false} -> create_database(conn)
      {:ok, true} -> :ok
      {:error, _} = error -> error
    end
  end

  defp create_database(conn) do
    case Server.create_database(conn, conn.database) do
      {:error, %Error{exception: @database_exists_exception}} = error ->
        if Server.database_exists?(conn, conn.database) == {:ok, true}, do: :ok, else: error

      result ->
        result
    end
  end

  defp drop_database(%{conn: conn} = route) do
    case Server.database_exists?(conn, conn.database) do
      {:ok, true} -> drop_under_lease(route)
      {:ok, false} -> :ok
      {:error, _} = error -> error
    end
  end

  defp drop_under_lease(%{conn: conn} = route) do
    case Lease.start(conn, @drop_lease_ms) do
      {:ok, lease} ->
        try do
          drop_with_fence(route, lease)
        after
          Lease.release(lease)
        end

      {:error, {:shutdown, error}} ->
        {:error, error}

      {:error, _} ->
        {:error, :schema_operation_failed}
    end
  end

  # Server commands use the admin connection. The lease covers the floor recheck and drop.
  defp drop_with_fence(%{conn: conn} = route, lease) do
    with {:ok, table, _fence} <- Lease.fence(lease),
         guarded = %{conn | migration_lease: table},
         :ok <- check_drop_floor(%{route | conn: guarded}),
         :ok <- Lease.check(guarded) do
      Server.drop_database(conn, conn.database)
    end
  end

  defp baseline(route, entry, modules, opts) do
    warning_key = make_ref()

    verify = fn conn ->
      verify_baseline(
        conn,
        entry.schema,
        route.target,
        opts[:assert_setting],
        warning_key
      )
    end

    try do
      result =
        Migrator.baseline(route.conn, modules, entry.version,
          namespace: namespace_name(route),
          assert_applied: opts[:assert_applied],
          verify: verify
        )

      warnings = take_warnings(warning_key)

      case result do
        {:ok, count} -> {:ok, count, warnings}
        {:error, _} = error -> error
      end
    after
      take_warnings(warning_key)
    end
  end

  defp take_warnings(key) do
    receive do
      {^key, warnings} -> warnings
    after
      0 -> []
    end
  end

  defp verify_baseline(conn, snapshot, target, asserted, warning_key) do
    with {:ok, changes, settings} <- Live.inspect_schema(conn, snapshot, target),
         :ok <- check_baseline(changes, settings, asserted),
         {:ok, warnings} <- Live.duplicates(conn, target.resources, snapshot) do
      send(self(), {warning_key, warnings})
      :ok
    end
  end

  defp check_baseline([_ | _] = changes, _settings, _asserted),
    do: {:error, {:schema_drift, changes}}

  defp check_baseline([], settings, asserted) do
    expected = MapSet.new(settings, fn {:unobservable, :index, reference} -> reference end)
    asserted = MapSet.new(asserted)

    cond do
      not MapSet.subset?(asserted, expected) -> {:error, :invalid_setting_assertion}
      asserted == expected -> :ok
      true -> {:error, {:unobservable_setting, settings}}
    end
  end

  defp namespace(route), do: [namespace: namespace_name(route)]
  defp namespace_name(route), do: "ash_arcadic_" <> Target.stream_id(route.target)

  defp report_result(route, :ok), do: report_result(route, {:ok, 0, []})
  defp report_result(route, {:ok, count}), do: report_result(route, {:ok, count, []})

  defp report_result(route, {:ok, count, warnings}),
    do: outcome(route, :ok, nil, count, warnings)

  defp report_result(route, {:error, {reason, details}})
       when reason in [:schema_drift, :unobservable_setting],
       do: outcome(route, :failed, reason, 0, details)

  defp report_result(route, {:error, reason}) do
    code = failure_code(reason)
    status = if code == :schema_outcome_unknown, do: :unknown, else: :failed
    outcome(route, status, code, 0, [])
  end

  defp failure_code(reason) when reason in @migration_failures, do: reason

  defp failure_code(reason)
       when reason in [
              :invalid_setting_assertion,
              :schema_history_invalid,
              :schema_outcome_unknown,
              :unmanaged_schema_resources
            ],
       do: reason

  defp failure_code({:unasserted_migration_versions, _}), do: :migration_assertion_required

  defp failure_code(%Error{reason: reason}) when reason in @migration_failures, do: reason

  defp failure_code(%Error{reason: reason})
       when reason in [
              :interrupted_migration,
              :migration_lease_lost,
              :timeout,
              :unexpected_response
            ],
       do: :schema_outcome_unknown

  defp failure_code(%Error{http_status: status}) when status in 500..599,
    do: :schema_outcome_unknown

  defp failure_code(%TransportError{}), do: :schema_outcome_unknown
  defp failure_code(_), do: :schema_operation_failed

  defp outcome(route, status, code, migrations, details) do
    %{
      target: route.target_number,
      database: route.database_number,
      status: status,
      migrations: migrations,
      code: code,
      details: details
    }
  end
end

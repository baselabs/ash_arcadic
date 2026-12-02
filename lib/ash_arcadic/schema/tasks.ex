# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Tasks do
  @moduledoc false

  alias Arcadic.{MigrationSource, Migrator, Server}
  alias Ash.Domain.Info, as: DomainInfo
  alias Ash.Mix.Tasks.Helpers
  alias AshArcadic.Schema.{Codegen, Target}

  @default_root "priv/arcadic_migrations"
  @switches [
    domains: :string,
    migrations_path: :string,
    name: :string,
    check: :boolean,
    dry_run: :boolean,
    dev: :boolean,
    allow_data_change: :boolean,
    to: :integer,
    steps: :integer
  ]
  @max_version 9_223_372_036_854_775_807
  @structural_failures [
    :authored_data_step_required,
    :duplicate_index_keys,
    :migration_locked,
    :populated_property,
    :populated_type,
    :required_property_has_nulls,
    :schema_command_failed,
    :schema_index_mismatch,
    :schema_property_mismatch,
    :schema_type_mismatch
  ]

  def generate(argv) do
    {opts, positional} = options(argv)
    targets = discover(opts)

    if targets != [] do
      opts = Keyword.put(opts, :name, codegen_name(opts, positional))
      root = opts[:migrations_path] || @default_root
      changes = Codegen.generate(targets, root, opts)
      show_generation(changes, opts[:dry_run])
    end

    :ok
  end

  def run(operation, argv) do
    {opts, _positional} = options(argv)
    targets = discover(opts)
    root = opts[:migrations_path] || @default_root
    options = operation_options(operation, targets, opts)

    targets
    |> Target.resolve_shared!()
    |> Enum.map(&load_source!(&1, root))
    |> Enum.with_index(1)
    |> Enum.map(&run_target(operation, &1, options))
    |> check_results!()
  end

  # Ash forwards flags for every installed extension and appends a nil --name.
  defp options(argv) do
    argv
    |> without_empty_name()
    |> OptionParser.parse(switches: @switches)
    |> parsed_options()
  end

  defp without_empty_name(["--name", nil | rest]), do: without_empty_name(rest)
  defp without_empty_name([arg | rest]), do: [arg | without_empty_name(rest)]
  defp without_empty_name([]), do: []

  defp parsed_options({opts, positional, invalid}) do
    own_flags = Enum.map(@switches, fn {key, _} -> "--" <> String.replace("#{key}", "_", "-") end)

    if Enum.any?(invalid, fn {flag, _} -> flag in own_flags end) do
      Mix.raise("Invalid AshArcadic schema task option.")
    end

    {opts, positional}
  end

  defp codegen_name(opts, positional) do
    case {opts[:name], positional} do
      {name, []} -> name
      {nil, [name]} -> name
      _ -> Mix.raise("Supply one migration name.")
    end
  end

  defp discover(opts) do
    Mix.Task.run("app.config")

    if opts[:domains] || configured_domains?() do
      args = if opts[:domains], do: ["--domains", opts[:domains]], else: []

      args
      |> Helpers.domains!()
      |> Enum.flat_map(&DomainInfo.resources/1)
      |> Target.derive()
    else
      []
    end
  end

  defp configured_domains? do
    apps = Mix.Project.apps_paths()
    projects = if apps, do: Map.keys(apps), else: [Mix.Project.config()[:app]]
    Enum.any?(projects, &(Application.get_env(&1, :ash_domains, []) != []))
  end

  defp operation_options(:rollback, targets, opts) when targets != [] do
    case {opts[:to], opts[:steps], length(targets)} do
      {version, nil, _} when version in 0..@max_version -> [to: version]
      {nil, nil, 1} -> [steps: 1]
      {nil, steps, 1} when steps in 1..@max_version -> [steps: steps]
      _ -> Mix.raise("Use --to VERSION to roll back multiple schema targets.")
    end
  end

  defp operation_options(_operation, _targets, _opts), do: []

  defp load_source!(target, root) do
    case Codegen.history(target.target, root) do
      [] -> Map.put(target, :modules, [])
      _ -> load_modules!(target, root)
    end
  end

  defp load_modules!(target, root) do
    directory = Target.directory(target.target, root)

    case MigrationSource.load(directory) do
      {:ok, modules} -> Map.put(target, :modules, modules)
      {:error, _} -> Mix.raise("Could not load generated ArcadeDB migrations.")
    end
  rescue
    _ -> Mix.raise("Could not load generated ArcadeDB migrations.")
  end

  defp run_target(operation, {target, number}, options) do
    result = perform(operation, target, options)
    report(result, number)
  rescue
    _ -> report({:error, :schema_operation_failed}, number)
  end

  defp perform(:migrate, %{modules: []}, _opts), do: :ok

  defp perform(:migrate, target, _opts),
    do: Migrator.migrate(target.conn, target.modules, namespace(target))

  defp perform(:rollback, target, opts),
    do: Migrator.rollback(target.conn, target.modules, opts ++ namespace(target))

  defp perform(:create, target, opts) do
    with :ok <- create_database(target) do
      perform(:migrate, target, opts)
    end
  end

  defp perform(:drop, %{owned?: true, conn: conn}, _opts) do
    case Server.database_exists?(conn, conn.database) do
      {:ok, true} -> Server.drop_database(conn, conn.database)
      {:ok, false} -> :ok
      {:error, _} = error -> error
    end
  end

  defp perform(:drop, target, _opts), do: perform(:rollback, target, to: 0)

  defp create_database(%{owned?: false}), do: :ok

  defp create_database(%{conn: conn}) do
    case Server.database_exists?(conn, conn.database) do
      {:ok, true} -> :ok
      {:ok, false} -> Server.create_database(conn, conn.database)
      {:error, _} = error -> error
    end
  end

  defp namespace(target), do: [namespace: "ash_arcadic_" <> Target.stream_id(target.target)]

  defp report({:ok, count}, number) do
    Mix.shell().info("Schema target ##{number} completed #{count} migrations.")
    :ok
  end

  defp report(:ok, number) do
    Mix.shell().info("Schema target ##{number} complete.")
    :ok
  end

  defp report({:error, reason}, number) when reason in @structural_failures do
    Mix.shell().error("Schema target ##{number} failed with code #{reason}.")
    :error
  end

  defp report({:error, _}, number) do
    Mix.shell().error("Schema operation failed for target ##{number}.")
    :error
  end

  defp check_results!(results) do
    if :error in results, do: Mix.raise("An ArcadeDB schema operation did not complete.")
    :ok
  end

  defp show_generation(changes, true) do
    Enum.each(changes, fn change ->
      if change.removed != [], do: Mix.shell().info("Squash development migrations.")
      if change.source, do: Mix.shell().info(change.source)
    end)
  end

  defp show_generation(changes, _), do: Enum.each(changes, &report_generation/1)

  defp report_generation(%{stem: nil}), do: Mix.shell().info("Removed development migrations.")
  defp report_generation(_change), do: Mix.shell().info("Generated an ArcadeDB migration.")
end

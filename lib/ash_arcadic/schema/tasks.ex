# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Tasks do
  @moduledoc false

  alias Ash.Domain.Info, as: DomainInfo
  alias Ash.Mix.Tasks.Helpers
  alias AshArcadic.Schema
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
    steps: :integer,
    target: :integer,
    version: :integer,
    assert_setting: :keep,
    assert_applied: :keep
  ]
  @max_version 9_223_372_036_854_775_807

  def generate(argv) do
    {opts, positional} = options(argv)

    if Keyword.has_key?(opts, :target) do
      Mix.raise("--target is unavailable for schema generation.")
    end

    targets = discover(opts) |> Target.managed()

    if targets != [] do
      opts = Keyword.put(opts, :name, codegen_name(opts, positional))
      root = opts[:migrations_path] || @default_root
      changes = Codegen.generate(targets, root, opts)
      show_generation(changes, opts[:dry_run])
    end

    :ok
  rescue
    error in Target.Invalid -> Mix.raise(Exception.message(error))
  end

  def run(operation, argv) do
    {opts, _positional} = options(argv)
    targets = discover(opts)
    root = opts[:migrations_path] || @default_root
    managed = Target.managed(targets)
    selection = select_target(managed, opts[:target])
    selected = if opts[:target], do: [Enum.at(managed, opts[:target] - 1)], else: managed
    options = operation_options(operation, selected, opts) ++ selection

    case Schema.run(operation, targets, root, options) do
      {:ok, outcomes} -> Enum.each(outcomes, &report/1)
      {:error, outcomes} -> fail_run!(outcomes)
    end
  rescue
    error in Target.Invalid -> Mix.raise(Exception.message(error))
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
      |> Target.derive(include_unmanaged: true)
    else
      []
    end
  end

  defp configured_domains? do
    apps = Mix.Project.apps_paths()
    projects = if apps, do: Map.keys(apps), else: [Mix.Project.config()[:app]]
    Enum.any?(projects, &(Application.get_env(&1, :ash_domains, []) != []))
  end

  defp operation_options(_, [], _opts), do: []

  defp operation_options(:rollback, targets, opts) do
    single? = match?([%Target{database: database}] when database != :context, targets)

    case {opts[:to], opts[:steps], single?} do
      {version, nil, _} when version in 0..@max_version -> [to: version]
      {nil, nil, true} -> [steps: 1]
      {nil, steps, true} when steps in 1..@max_version -> [steps: steps]
      _ -> Mix.raise("Use --to VERSION to roll back a schema fleet.")
    end
  end

  defp operation_options(:baseline, targets, opts) do
    version = opts[:version]

    unless version in 1..@max_version do
      Mix.raise("Supply a positive --version to baseline an ArcadeDB schema.")
    end

    if length(targets) > 1 and is_nil(opts[:target]) do
      Mix.raise("Supply --target NUMBER to baseline one schema target.")
    end

    [
      version: version,
      assert_applied: Enum.map(Keyword.get_values(opts, :assert_applied), &asserted_version!/1),
      assert_setting: Keyword.get_values(opts, :assert_setting)
    ]
  end

  defp operation_options(_operation, _targets, _opts), do: []

  defp select_target(_targets, nil), do: []

  defp select_target(targets, number) do
    if number > 0 and number <= length(targets) do
      [target: number]
    else
      Mix.raise("The schema target number is outside the configured target list.")
    end
  end

  defp asserted_version!(text) do
    case Integer.parse(text) do
      {version, ""} when version in 1..@max_version -> version
      _ -> Mix.raise("Each --assert-applied must name a positive migration version.")
    end
  end

  defp report(outcome) do
    prefix = "Schema target ##{outcome.target}, database ##{outcome.database}"

    if outcome.status == :ok do
      Mix.shell().info("#{prefix} completed (#{outcome.migrations} migrations).")
    else
      Mix.shell().error("#{prefix} #{outcome.status} with code #{outcome.code}.")
    end

    Enum.each(outcome.details, &report_detail(prefix, &1))
  end

  defp report_detail(prefix, {:cross_tenant_primary_keys, :type, name}) do
    Mix.shell().info("#{prefix} warning: cross-tenant duplicate primary keys on #{name}.")
  end

  defp report_detail(prefix, {:duplicate_index_keys, :type, name}) do
    Mix.shell().error("#{prefix} duplicate index keys on type #{name}.")
  end

  defp report_detail(prefix, {:unobservable, :index, reference}) do
    Mix.shell().info("#{prefix} warning: index setting #{reference} is unobservable.")
  end

  defp report_detail(prefix, {change, kind, name}),
    do: Mix.shell().error("#{prefix} #{change} #{kind} #{name}.")

  @spec fail_run!([Schema.outcome()]) :: no_return()
  defp fail_run!(outcomes) do
    Enum.each(outcomes, &report/1)
    Mix.raise("An ArcadeDB schema operation did not complete.")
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

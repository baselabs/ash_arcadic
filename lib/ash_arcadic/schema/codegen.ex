# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Codegen do
  @moduledoc false

  alias Ash.Error.Framework.PendingCodegen
  alias AshArcadic.Schema.{History, Plan, Snapshot, Target}

  @max_version 9_223_372_036_854_775_807

  def generate([], _root, _opts), do: []

  def generate(targets, root, opts) do
    name = migration_name(opts)

    changes = planned_changes(targets, root, name, opts)

    cond do
      opts[:check] && changes != [] ->
        raise PendingCodegen, diff: List.duplicate(:migration, length(changes))

      opts[:dry_run] || changes == [] ->
        changes

      is_nil(name) ->
        Mix.raise("Supply a migration name or pass --dev.")

      true ->
        publish_locked(targets, root, name, opts)
    end
  rescue
    error in History.Invalid -> Mix.raise(Exception.message(error))
    File.Error -> Mix.raise("Could not write generated migration history.")
  end

  defp planned_changes(targets, root, name, opts) do
    targets
    |> Enum.map(&plan(&1, root, name, opts))
    |> Enum.reject(&is_nil/1)
  end

  defp plan(target, root, name, opts) do
    current = Snapshot.build(target)
    entries = History.read!(target, root)
    {named, dev} = Enum.split_while(entries, &(not &1.dev?))
    {base, removed} = if opts[:dev], do: {entries, []}, else: {named, dev}
    latest = List.last(base)
    previous = if latest, do: latest.schema, else: %{}

    if current != previous or removed != [] do
      generate_change(target, root, name, opts, {current, previous, latest, entries, removed})
    end
  end

  defp generate_change(target, root, name, opts, state) do
    {current, previous, latest, entries, removed} = state
    directory = Target.directory(target, root)
    plan = Plan.build(previous, current, opts[:allow_data_change] == true)

    if (plan.data_changes != [] or plan.decimal_fields != []) and opts[:dev] do
      Mix.raise("An authored data change requires a named migration.")
    end

    if current == previous do
      %{directory: directory, removed: removed, stem: nil, source: nil, snapshot: nil}
    else
      build_change(target, directory, {current, latest, entries, removed}, name, plan)
    end
  end

  defp build_change(target, directory, {current, latest, entries, removed}, name, plan) do
    last = List.last(entries)
    version = if last, do: last.version + 1, else: 1

    if version > @max_version,
      do: Mix.raise("Migration versions are exhausted for a schema target.")

    stem = String.pad_leading(Integer.to_string(version), 19, "0") <> "_" <> (name || "preview")
    previous = if latest, do: latest.hash
    stream = Target.stream_id(target)

    snapshot =
      History.canonical(%{
        "format" => 1,
        "stream" => stream,
        "version" => version,
        "stem" => stem,
        "previous" => previous,
        "schema" => current
      }) <> "\n"

    source = History.header(History.digest(snapshot), previous) <> render(stream, version, plan)
    %{directory: directory, removed: removed, stem: stem, source: source, snapshot: snapshot}
  end

  defp render(stream, version, plan) do
    authored? = plan.data_changes != [] or plan.decimal_fields != []

    """
    defmodule AshArcadic.GeneratedMigration.S#{stream}.V#{version} do
      @behaviour Arcadic.Migration
      alias AshArcadic.Schema.Migration

      @up #{literal(plan.up)}
      @down #{literal(plan.down)}
    #{data_attributes("@data_fields", plan.data_changes)}#{data_attributes("@decimal_fields", plan.decimal_fields)}
      @impl true
      def version, do: #{version}

      @impl true
      def schema_only?, do: #{not authored?}

      @impl true
      def up(conn) do
    #{up_direction(plan)}
      end

      @impl true
      def preflight_down(conn) do
    #{down_preflight(authored?)}
      end

      @impl true
      def down(conn) do
    #{direction(:down, authored?)}
      end
    #{authored_step(authored?)}
    end
    """
  end

  defp literal(term),
    do: inspect(term, pretty: true, limit: :infinity, printable_limit: :infinity)

  defp data_attributes(_attribute, []), do: ""
  defp data_attributes(attribute, fields), do: "  " <> attribute <> " " <> literal(fields) <> "\n"

  defp up_direction(%{data_changes: [], decimal_fields: []}) do
    """
        with :ok <- Migration.preflight(conn, @up) do
          Migration.execute(conn, @up)
        end
    """
    |> String.trim_trailing()
  end

  defp up_direction(plan) do
    authored =
      if plan.data_changes == [] do
        []
      else
        ["&Migration.empty_properties(&1, @data_fields)", "&authored_step(&1, :up)"]
      end

    format =
      if plan.decimal_fields == [],
        do: [],
        else: ["&Migration.ordered_decimals(&1, @decimal_fields)"]

    steps = authored ++ format ++ ["&Migration.preflight(&1, @up)"]

    """
        Migration.execute(conn, @up, [
          #{Enum.join(steps, ",\n      ")}
        ])
    """
    |> String.trim_trailing()
  end

  defp direction(:down, false) do
    """
        with :ok <- preflight_down(conn) do
          Migration.execute(conn, @down)
        end
    """
    |> String.trim_trailing()
  end

  defp direction(:down, true) do
    """
        Migration.execute(conn, @down, [&preflight_down/1, &authored_step(&1, :down)])
    """
    |> String.trim_trailing()
  end

  defp down_preflight(false), do: "    Migration.preflight(conn, @down)"
  defp down_preflight(true), do: "    authored_step(conn, :preflight_down)"

  defp authored_step(false), do: ""

  defp authored_step(true) do
    """

      # Author any data steps called above, including a read-only down preflight.
      # Keep the population or stored-format checks for populated properties.
      # Keep schema_only?/0 false when a direction contains a data step.
      defp authored_step(_conn, _direction), do: {:error, :authored_data_step_required}
    """
    |> String.trim_trailing()
    |> Kernel.<>("\n")
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp publish_locked(targets, root, name, opts) do
    File.mkdir_p!(root)
    lock = Path.join(root, ".ash_arcadic_codegen_lock")

    case File.mkdir(lock) do
      :ok ->
        try do
          targets |> planned_changes(root, name, opts) |> publish()
        after
          File.rmdir!(lock)
        end

      {:error, _} ->
        Mix.raise("Could not acquire the local schema generation lock.")
    end
  end

  defp publish(changes) do
    Enum.each(changes, fn change ->
      if change.stem, do: write_pair(change)
      Enum.each(change.removed, &remove_pair(change.directory, &1.stem))
    end)

    changes
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp write_pair(change) do
    File.mkdir_p!(change.directory)
    base = Path.join(change.directory, change.stem)
    snapshot = base <> ".json"
    File.write!(snapshot, change.snapshot, [:exclusive])

    case File.write(base <> ".exs", change.source, [:exclusive]) do
      :ok ->
        :ok

      {:error, _} ->
        File.rm!(snapshot)
        Mix.raise("Could not write generated migration history.")
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp remove_pair(directory, stem) do
    base = Path.join(directory, stem)
    File.rm!(base <> ".exs")
    File.rm!(base <> ".json")
  end

  defp migration_name(opts) do
    name = opts[:name]

    cond do
      opts[:dev] && name ->
        Mix.raise("Use a migration name or --dev.")

      opts[:dev] ->
        "dev"

      name && (name == "dev" or not Regex.match?(~r/\A[a-z][a-z0-9_]{0,63}\z/, name)) ->
        Mix.raise("Use a snake_case migration name of at most 64 characters, other than dev.")

      true ->
        name
    end
  end
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Schema.Codegen do
  @moduledoc false

  alias Ash.Error.Framework.PendingCodegen
  alias AshArcadic.Schema.{Plan, Snapshot, Target}

  @max_version 9_223_372_036_854_775_807
  @stem ~r/\A([0-9]{19})_([a-z][a-z0-9_]{0,63})\z/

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
    File.Error -> Mix.raise("Could not write generated migration history.")
  end

  defp planned_changes(targets, root, name, opts) do
    targets
    |> Enum.map(&plan(&1, root, name, opts))
    |> Enum.reject(&is_nil/1)
  end

  def history(target, root) do
    directory = Target.directory(target, root)

    case File.ls(directory) do
      {:ok, files} -> read_history(directory, files, Target.stream_id(target))
      {:error, :enoent} -> []
      {:error, _} -> invalid_history!()
    end
  end

  defp read_history(directory, files, stream) do
    files
    |> Enum.filter(&(Path.extname(&1) in [".json", ".exs"]))
    |> Enum.group_by(&Path.rootname/1, &Path.extname/1)
    |> Enum.sort()
    |> Enum.map_reduce({0, nil}, fn {stem, extensions}, {last_version, predecessor} ->
      entry = read_entry(directory, stem, extensions, stream, predecessor)
      if entry.version <= last_version, do: invalid_history!()
      {entry, {entry.version, entry.hash}}
    end)
    |> elem(0)
    |> validate_dev_suffix!()
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp read_entry(directory, stem, extensions, stream, predecessor) do
    with [".exs", ".json"] <- Enum.sort(extensions),
         [_, version_text, name] <- Regex.run(@stem, stem),
         {version, ""} when version <= @max_version <- Integer.parse(version_text),
         {:ok, raw} <- File.read(Path.join(directory, stem <> ".json")),
         {:ok, envelope} <- Jason.decode(raw),
         %{
           "format" => 1,
           "stream" => ^stream,
           "version" => ^version,
           "stem" => ^stem,
           "previous" => ^predecessor,
           "schema" => schema
         }
         when is_map(schema) <- envelope,
         true <- raw == canonical(envelope) <> "\n",
         hash = digest(raw),
         {:ok, source} <- File.read(Path.join(directory, stem <> ".exs")),
         true <- String.starts_with?(source, header(hash, predecessor)) do
      %{stem: stem, version: version, hash: hash, schema: schema, dev?: name == "dev"}
    else
      _ -> invalid_history!()
    end
  end

  defp validate_dev_suffix!(entries) do
    {_named, dev} = Enum.split_while(entries, &(not &1.dev?))
    unless Enum.all?(dev, & &1.dev?), do: invalid_history!()
    entries
  end

  defp plan(target, root, name, opts) do
    current = Snapshot.build(target)
    entries = history(target, root)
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

    if plan.data_changes != [] and opts[:dev] do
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
      canonical(%{
        "format" => 1,
        "stream" => stream,
        "version" => version,
        "stem" => stem,
        "previous" => previous,
        "schema" => current
      }) <> "\n"

    source = header(digest(snapshot), previous) <> render(stream, version, plan)
    %{directory: directory, removed: removed, stem: stem, source: source, snapshot: snapshot}
  end

  defp render(stream, version, plan) do
    authored? = plan.data_changes != []

    """
    defmodule AshArcadic.GeneratedMigration.S#{stream}.V#{version} do
      @behaviour Arcadic.Migration
      alias AshArcadic.Schema.Migration

      @up #{literal(plan.up)}
      @down #{literal(plan.down)}
    #{data_attributes(plan.data_changes)}
      @impl true
      def version, do: #{version}

      @impl true
      def schema_only?, do: #{not authored?}

      @impl true
      def up(conn) do
    #{direction(:up, authored?)}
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

  defp data_attributes([]), do: ""
  defp data_attributes(fields), do: "  @data_fields " <> literal(fields) <> "\n"

  defp direction(:up, false) do
    """
        with :ok <- Migration.preflight(conn, @up) do
          Migration.execute(conn, @up)
        end
    """
    |> String.trim_trailing()
  end

  defp direction(:up, true) do
    """
        with :ok <- Migration.empty_properties(conn, @data_fields),
             :ok <- authored_step(conn, :up),
             :ok <- Migration.preflight(conn, @up) do
          Migration.execute(conn, @up)
        end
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
        with :ok <- preflight_down(conn),
             :ok <- authored_step(conn, :down) do
          Migration.execute(conn, @down)
        end
    """
    |> String.trim_trailing()
  end

  defp down_preflight(false), do: "    Migration.preflight(conn, @down)"
  defp down_preflight(true), do: "    authored_step(conn, :preflight_down)"

  defp authored_step(false), do: ""

  defp authored_step(true) do
    """

      # Author and review the up body, down body, and read-only down preflight.
      # The up population check guards the default DDL plan. For a populated
      # property, retain an explicit precondition and write its data conversion.
      # Keep schema_only?/0 false when a direction contains a data step.
      defp authored_step(_conn, _direction), do: {:error, :authored_data_step_required}
    """
    |> String.trim_trailing()
    |> Kernel.<>("\n")
  end

  defp header(hash, predecessor) do
    """
    # Generated by AshArcadic. Commit the migration and its snapshot together.
    # ash_arcadic snapshot sha256: #{hash}
    # ash_arcadic previous sha256: #{predecessor || "none"}

    """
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

  defp canonical(value), do: value |> ordered() |> Jason.encode!()

  defp ordered(map) when is_map(map) do
    map |> Enum.sort() |> Enum.map(fn {k, v} -> {k, ordered(v)} end) |> Jason.OrderedObject.new()
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value

  defp digest(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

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

  @spec invalid_history!() :: no_return()
  defp invalid_history!, do: Mix.raise("Generated migration history is inconsistent.")
end

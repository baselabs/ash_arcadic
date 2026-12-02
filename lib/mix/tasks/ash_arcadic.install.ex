# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.AshArcadic.Install do
    @shortdoc "Scaffold an ArcadeDB client and configure Ash setup aliases."
    @moduledoc """
    #{@shortdoc}

    Run this task with `mix igniter.install ash_arcadic`.
    """

    use Igniter.Mix.Task

    alias Igniter.Project.Application, as: ProjectApplication
    alias Igniter.Project.Config
    alias Igniter.Project.Formatter
    alias Igniter.Project.Module, as: ProjectModule
    alias Igniter.Project.TaskAliases

    @impl true
    def igniter(igniter) do
      app = ProjectApplication.app_name(igniter)
      client = ProjectModule.module_name(igniter, "GraphClient")

      igniter
      |> Formatter.import_dep(:ash_arcadic)
      |> ProjectModule.find_and_update_or_create_module(client, client_body(app), &{:ok, &1})
      |> Config.configure_new("config.exs", :ash, [:default_string_length_count], :codepoints)
      |> configure_client(app, client)
      |> TaskAliases.add_alias("setup", ["ash.setup"], if_exists: :append)
      |> TaskAliases.add_alias("test", ["ash.setup --quiet", "test"],
        if_exists: {:prepend, "ash.setup --quiet"}
      )
      |> Igniter.add_notice(
        "Set the ArcadeDB connection environment variables and declare #{inspect(client)} " <>
          "in each AshArcadic resource's arcade block."
      )
    end

    defp configure_client(igniter, app, client) do
      fields = [
        url: "ARCADEDB_URL",
        database: "ARCADEDB_DATABASE",
        username: "ARCADEDB_USERNAME",
        password: "ARCADEDB_PASSWORD"
      ]

      Enum.reduce(fields, igniter, &configure_connection_field(&2, app, client, &1))
    end

    defp configure_connection_field(igniter, app, client, {key, variable}) do
      code = quote(do: System.get_env(unquote(variable)))
      Config.configure_new(igniter, "runtime.exs", app, [client, key], {:code, code})
    end

    defp client_body(app) do
      """
      @behaviour AshArcadic.Client

      @impl true
      def conn do
        options = Application.get_env(#{inspect(app)}, __MODULE__, [])
        url = required(options, :url)
        database = required(options, :database)
        username = required(options, :username)
        password = required(options, :password)

        Arcadic.connect(url, database, auth: {username, password})
      end

      defp required(options, key) do
        case Keyword.get(options, key) do
          value when is_binary(value) and value != "" -> value
          _ -> raise ArgumentError, "Missing ArcadeDB runtime configuration for \#{key}."
        end
      end
      """
    end
  end
else
  defmodule Mix.Tasks.AshArcadic.Install do
    @shortdoc "Scaffold an ArcadeDB client and configure Ash setup aliases."
    @moduledoc @shortdoc

    use Mix.Task

    @impl Mix.Task
    @spec run([String.t()]) :: no_return()
    def run(_argv), do: Mix.raise("Install Igniter before running ash_arcadic.install.")
  end
end

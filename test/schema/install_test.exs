# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Igniter.Test) do
  defmodule AshArcadic.Schema.InstallTest do
    use ExUnit.Case, async: true

    alias Igniter.Test

    test "installer adds runtime configuration, a client, and generic Ash task aliases once" do
      installed =
        Test.test_project(app_name: :graph_example)
        |> Igniter.compose_task("ash_arcadic.install", [])
        |> Test.apply_igniter!()

      files = installed.assigns.test_files
      assert files["lib/graph_example/graph_client.ex"] =~ "@behaviour AshArcadic.Client"
      assert files["config/runtime.exs"] =~ ~s|System.get_env("ARCADEDB_PASSWORD")|
      assert files["config/config.exs"] =~ "default_string_length_count: :codepoints"
      assert files["mix.exs"] =~ ~s(setup: ["ash.setup"])
      assert files["mix.exs"] =~ ~s(test: ["ash.setup --quiet", "test"])
      assert files[".formatter.exs"] =~ "import_deps: [:ash_arcadic]"

      assert installed
             |> Igniter.compose_task("ash_arcadic.install", [])
             |> Test.diff(color?: false)
             |> String.trim() == ""
    end
  end
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshArcadic.Baseline do
  @shortdoc "Adopt an existing ArcadeDB schema at a generated snapshot version."
  @moduledoc @shortdoc

  use Mix.Task

  alias AshArcadic.Schema.Tasks

  @impl Mix.Task
  def run(argv), do: Tasks.run(:baseline, argv)
end

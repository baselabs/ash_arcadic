# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshArcadic.GenerateMigrations do
  @shortdoc "Generate versioned ArcadeDB migrations from Ash resources."
  @moduledoc @shortdoc

  use Mix.Task

  alias AshArcadic.Schema.Tasks

  @impl Mix.Task
  def run(argv), do: Tasks.generate(argv)
end

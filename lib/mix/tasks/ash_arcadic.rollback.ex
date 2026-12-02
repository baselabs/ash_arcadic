# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshArcadic.Rollback do
  @shortdoc "Reverse migrations on shared ArcadeDB databases."
  @moduledoc @shortdoc

  use Mix.Task

  alias AshArcadic.Schema.Tasks

  @impl Mix.Task
  def run(argv), do: Tasks.run(:rollback, argv)
end

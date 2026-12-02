# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshArcadic.Drop do
  @shortdoc "Tear down the managed schema in ArcadeDB database targets."
  @moduledoc @shortdoc

  use Mix.Task

  alias AshArcadic.Schema.Tasks

  @impl Mix.Task
  def run(argv), do: Tasks.run(:drop, argv)
end

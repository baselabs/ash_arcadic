# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.ArcadicRequirementTest do
  use ExUnit.Case, async: true

  # Arcadic 4.0.0 returns gRPC rows in a different shape from HTTP rows. The requirement
  # admits 3.1 and every 4.x release from 4.0.1, and nothing from 5.0.
  test "the arcadic requirement admits 3.1 and 4.0.1 through 4.x only" do
    {:arcadic, requirement} = List.keyfind(Mix.Project.config()[:deps], :arcadic, 0)

    for version <- ~w(3.1.0 3.9.0 4.0.1 4.1.0 4.99.0) do
      assert {version, Version.match?(version, requirement)} == {version, true}
    end

    for version <- ~w(3.0.0 4.0.0 5.0.0 5.0.0-rc.1) do
      assert {version, Version.match?(version, requirement)} == {version, false}
    end
  end
end

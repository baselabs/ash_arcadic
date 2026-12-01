# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic do
  @moduledoc """
  Backs Ash Framework resources with an ArcadeDB graph.

  Use `AshArcadic.DataLayer` to declare graph resources and
  `AshArcadic.Client` to supply their connections. Ash actions apply policy
  and tenancy rules, and the data layer sends parameterized operations through
  the Arcadic client.
  """
end

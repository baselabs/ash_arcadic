# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Functions.Like do
  @moduledoc false
  use Ash.Query.Function, name: :like, predicate?: true

  @impl true
  def args, do: [[:string, :string]]

  @impl true
  def returns, do: [:boolean]
end

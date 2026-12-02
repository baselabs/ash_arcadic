# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Errors.UnsupportedFilter do
  @moduledoc """
  Reports a filter operation that AshArcadic cannot translate to Cypher.
  The error includes the operator or function and the referenced field name.
  """
  use Splode.Error, fields: [:operator, :field], class: :invalid

  def message(%{operator: operator, field: nil}),
    do: "Unsupported filter operator: #{inspect(operator)}"

  def message(%{operator: operator, field: field}),
    do: "Unsupported filter operator: #{inspect(operator)} on field #{inspect(field)}"
end

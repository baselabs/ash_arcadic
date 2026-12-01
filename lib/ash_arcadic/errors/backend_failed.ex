# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Errors.BackendFailed do
  @moduledoc "A redacted ArcadeDB transport, server, or stored-data failure."

  use Splode.Error, fields: [:operation, :reason], class: :unknown

  def message(%{operation: operation, reason: reason}), do: "#{operation} failed: #{reason}"
end

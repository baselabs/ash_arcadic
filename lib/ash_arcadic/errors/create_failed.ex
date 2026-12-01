# SPDX-FileCopyrightText: 2026 baselabs
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Errors.CreateFailed do
  @moduledoc "Error for failed create operations. Carries only resource + structural reason."
  use Splode.Error, fields: [:resource, :reason], class: :invalid

  def message(%{resource: resource, reason: reason}),
    do: "Create failed for #{inspect(resource)}: #{inspect(reason)}"
end

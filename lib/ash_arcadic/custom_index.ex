# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.CustomIndex do
  @moduledoc "An additional index declared in the resource's `custom_indexes` section."

  defstruct [:name, :fields, :__spark_metadata__, unique?: false, nulls: :skip]

  @type t :: %__MODULE__{
          name: atom() | nil,
          fields: [atom()],
          unique?: boolean(),
          nulls: :skip | :index | :error
        }
end

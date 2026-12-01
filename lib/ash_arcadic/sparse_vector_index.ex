# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.SparseVectorIndex do
  @moduledoc """
  Describes a sparse vector index declared with `sparse_vector_index`.
  The host provisions the physical index over the token and weight properties.
  """

  defstruct [
    :name,
    :tokens,
    :weights,
    __identifier__: nil,
    __spark_metadata__: nil
  ]

  @type t :: %__MODULE__{
          name: atom(),
          tokens: atom(),
          weights: atom()
        }
end

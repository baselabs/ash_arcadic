# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.VectorIndex do
  @moduledoc """
  Describes a dense vector index declared with the `vector_index` resource DSL.
  The host provisions the physical index with the same dimensions and similarity.
  """

  defstruct [
    :name,
    :dimensions,
    similarity: :cosine,
    __identifier__: nil,
    __spark_metadata__: nil
  ]

  @type similarity :: :cosine | :dot_product | :euclidean

  @type t :: %__MODULE__{
          name: atom(),
          dimensions: pos_integer(),
          similarity: similarity()
        }
end

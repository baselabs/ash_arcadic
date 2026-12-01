# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.FullTextIndex do
  @moduledoc """
  Declaration for a full-text index in an `arcade do … end` block. The logical `name`
  is used by standalone full-text searches and hybrid arms. The ordered `properties`
  list identifies the ArcadeDB `Type[p1,p2]` index.

  The host creates the index with `Arcadic.FullText.create_index/4`, using the same
  properties in the same order. Each property must be a stored, non-sensitive
  `:string` or `:ci_string` attribute.
  """

  defstruct [:name, :properties, __identifier__: nil, __spark_metadata__: nil]

  @type t :: %__MODULE__{name: atom(), properties: [atom(), ...]}
end

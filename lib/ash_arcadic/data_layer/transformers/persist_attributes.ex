# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Transformers.PersistAttributes do
  @moduledoc false
  use Spark.Dsl.Transformer

  alias AshArcadic.DataLayer.Info
  alias Spark.Dsl.Transformer

  @impl true
  def transform(dsl_state) do
    {:ok,
     dsl_state
     |> Transformer.persist(:ash_arcadic_attribute_map, Info.build_attribute_map(dsl_state))
     |> Transformer.persist(:ash_arcadic_attribute_types, Info.build_attribute_types(dsl_state))}
  end
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Transformers.EnsureLabelled do
  @moduledoc false
  # Internal DSL-compile transformer: if no `:label` is configured, defaults it
  # to the resource module's short name (e.g. `MyApp.Entity` → `"Entity"`).

  use Spark.Dsl.Transformer

  alias Spark.Dsl.Transformer, as: Tx

  def after?(_), do: false

  def before?(_), do: false

  def transform(dsl_state) do
    case Tx.fetch_option(dsl_state, [:arcade], :label) do
      {:ok, _label} ->
        {:ok, dsl_state}

      :error ->
        label = dsl_state |> Tx.get_persisted(:module) |> Module.split() |> List.last()
        {:ok, Tx.set_option(dsl_state, [:arcade], :label, label)}
    end
  end
end

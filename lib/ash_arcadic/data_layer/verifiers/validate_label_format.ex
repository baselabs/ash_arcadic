# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateLabelFormat do
  @moduledoc false
  # Validates the (possibly EnsureLabelled-defaulted) label is a valid ArcadeDB
  # identifier. Runs after all transformers, so it sees the defaulted value.
  use Spark.Dsl.Verifier
  alias AshArcadic.Identifier
  alias Spark.Dsl.Transformer
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    label = Verifier.get_option(dsl_state, [:arcade], :label)

    if Identifier.valid?(label) do
      :ok
    else
      {:error,
       DslError.exception(
         module: Verifier.get_persisted(dsl_state, :module),
         path: [:arcade, :label],
         location:
           Transformer.get_opt_anno(dsl_state, [:arcade], :label) ||
             Transformer.get_section_anno(dsl_state, [:arcade]),
         message:
           "Invalid label: must be a valid ArcadeDB identifier " <>
             "(start with a letter, then letters/digits/underscores, ≤128 bytes)."
       )}
    end
  end
end

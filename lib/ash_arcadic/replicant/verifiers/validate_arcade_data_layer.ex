# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant.Verifiers.ValidateArcadeDataLayer do
  @moduledoc false
  use Spark.Dsl.Verifier
  alias Ash.Resource.Info, as: ResourceInfo
  alias AshArcadic.DataLayer
  alias Spark.Dsl.Transformer
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    module = Verifier.get_persisted(dsl_state, :module)

    case ResourceInfo.data_layer(module) do
      DataLayer ->
        :ok

      other ->
        {:error,
         DslError.exception(
           module: module,
           path: [:replicant],
           location: Transformer.get_section_anno(dsl_state, [:replicant]),
           message:
             "a `replicant` mirror target must use the AshArcadic data layer (got " <>
               "#{inspect(other)}): the CDC sink mirrors rows through AshArcadic's own " <>
               "write machinery — `use Ash.Resource, data_layer: AshArcadic.DataLayer`."
         )}
    end
  end
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant.Verifiers.ValidatePrimaryKeyNotSensitive do
  @moduledoc false
  use Spark.Dsl.Verifier
  alias Spark.Dsl.Transformer
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    sensitive = Verifier.get_option(dsl_state, [:arcade], :sensitive, [])

    offending =
      dsl_state
      |> Verifier.get_entities([:attributes])
      |> Enum.find(&(&1.primary_key? and &1.name in sensitive))

    case offending do
      nil ->
        :ok

      attr ->
        {:error,
         DslError.exception(
           module: Verifier.get_persisted(dsl_state, :module),
           path: [:arcade, :sensitive],
           location: Transformer.get_opt_anno(dsl_state, [:arcade], :sensitive),
           message:
             "the primary-key attribute #{inspect(attr.name)} of a `replicant` mirror " <>
               "cannot be `sensitive`: the sink builds the mirror identity from the source " <>
               "row's PLAINTEXT key to MATCH the vertex (upsert/destroy), and AshArcadic holds " <>
               "no key to encrypt it — so a sensitive PK would leak the classified value into " <>
               "the identity AND break idempotent matching. Model the identity as a " <>
               "non-sensitive key (mirroring the R3 rule that the tenant discriminator " <>
               "cannot be sensitive)."
         )}
    end
  end
end

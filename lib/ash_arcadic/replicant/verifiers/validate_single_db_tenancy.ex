# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant.Verifiers.ValidateSingleDbTenancy do
  @moduledoc false
  use Spark.Dsl.Verifier
  alias Spark.Dsl.Transformer
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    case Verifier.get_option(dsl_state, [:multitenancy], :strategy) do
      :context ->
        {:error,
         DslError.exception(
           module: Verifier.get_persisted(dsl_state, :module),
           path: [:multitenancy, :strategy],
           location: Transformer.get_opt_anno(dsl_state, [:multitenancy], :strategy),
           message:
             "a `replicant` resource must not use `:context` multitenancy: a `:context` " <>
               "mirror maps tenants to different ArcadeDB databases, so a tenant-blind " <>
               "Postgres transaction's cross-tenant writes fail `:cross_database_transaction`, " <>
               "shattering effect-once. Use `:attribute` (single-database) tenancy or none."
         )}

      _strategy ->
        :ok
    end
  end
end

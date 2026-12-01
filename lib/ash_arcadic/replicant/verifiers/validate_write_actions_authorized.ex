# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant.Verifiers.ValidateWriteActionsAuthorized do
  @moduledoc false
  use Spark.Dsl.Verifier
  alias Spark.Dsl.Entity
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @write_action_types [:create, :update, :destroy]

  @impl true
  def verify(dsl_state) do
    write_actions =
      dsl_state
      |> Verifier.get_entities([:actions])
      |> Enum.filter(&(&1.type in @write_action_types))

    authorizers = Verifier.get_persisted(dsl_state, :authorizers) || []

    if write_actions == [] or authorizers != [] do
      :ok
    else
      unlocked = Enum.map(write_actions, & &1.name)

      {:error,
       DslError.exception(
         module: Verifier.get_persisted(dsl_state, :module),
         path: [:actions],
         location: write_actions |> hd() |> Entity.anno(),
         message:
           "a `replicant` resource with write action(s) #{inspect(unlocked)} declares no " <>
             "authorizer, so those actions are ungated and the effect-once seam-lock is " <>
             "absent: any caller could write the mirror directly, not just the CDC sink. " <>
             "Add an authorizer (e.g. `authorizers: [Ash.Policy.Authorizer]`) that forbids " <>
             "the write actions by default (e.g. `forbid_if always()`); the sink bypasses it " <>
             "with `authorize?: false`."
       )}
    end
  end
end

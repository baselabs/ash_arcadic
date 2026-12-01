# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateMultitenancyAttr do
  @moduledoc false
  use Spark.Dsl.Verifier
  alias AshArcadic.Cast
  alias Spark.Dsl.Transformer
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    strategy = Verifier.get_option(dsl_state, [:multitenancy], :strategy)
    attribute = Verifier.get_option(dsl_state, [:multitenancy], :attribute)
    skip = Verifier.get_option(dsl_state, [:arcade], :skip, [])
    module = Verifier.get_persisted(dsl_state, :module)

    with :ok <- not_skipped(dsl_state, module, strategy, attribute, skip) do
      not_binary(dsl_state, module, strategy, attribute)
    end
  end

  defp not_skipped(dsl_state, module, :attribute, attribute, skip) do
    if attribute in skip do
      {:error,
       DslError.exception(
         module: module,
         path: [:arcade, :skip],
         location: Transformer.get_opt_anno(dsl_state, [:arcade], :skip),
         message:
           "the multitenancy attribute #{inspect(attribute)} must not appear in " <>
             "`arcade do skip [...]`: the discriminator would never be written, so the tenant " <>
             "filter Ash injects on reads matches nothing (fail-open isolation)."
       )}
    else
      :ok
    end
  end

  defp not_skipped(_dsl_state, _module, _strategy, _attribute, _skip), do: :ok

  defp not_binary(dsl_state, module, :attribute, attribute) do
    binary? =
      dsl_state
      |> Verifier.get_entities([:attributes])
      |> Enum.find(&(&1.name == attribute))
      |> case do
        nil -> false
        attr -> Cast.binary_storage?(attr.type, attr.constraints)
      end

    if binary? do
      {:error,
       DslError.exception(
         module: module,
         path: [:multitenancy, :attribute],
         location: Transformer.get_opt_anno(dsl_state, [:multitenancy], :attribute),
         message:
           "the multitenancy attribute #{inspect(attribute)} must not be binary-storage-" <>
             "typed: the discriminator is a plaintext comparator across the vertex filter and " <>
             "traversal per-node scoping; a tag/base64 discriminator would scope inconsistently."
       )}
    else
      :ok
    end
  end

  defp not_binary(_dsl_state, _module, _strategy, _attribute), do: :ok
end

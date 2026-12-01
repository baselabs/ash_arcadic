# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateSparseVectorIndex do
  @moduledoc false
  use Spark.Dsl.Verifier
  alias Spark.Dsl.Entity
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    sparse =
      dsl_state
      |> Verifier.get_entities([:arcade])
      |> Enum.filter(&match?(%AshArcadic.SparseVectorIndex{}, &1))

    if sparse == [], do: :ok, else: do_verify(dsl_state, sparse)
  end

  defp do_verify(dsl_state, sparse) do
    module = Verifier.get_persisted(dsl_state, :module)
    skip = Verifier.get_option(dsl_state, [:arcade], :skip, [])
    sensitive = Verifier.get_option(dsl_state, [:arcade], :sensitive, [])
    attrs = Verifier.get_entities(dsl_state, [:attributes])
    by_name = Map.new(attrs, &{&1.name, &1})

    each_index(module, sparse, by_name, skip, sensitive)
  end

  defp each_index(module, sparse, by_name, skip, sensitive) do
    Enum.reduce_while(sparse, :ok, fn index, :ok ->
      case verify_index(index, by_name, skip, sensitive) do
        :ok -> {:cont, :ok}
        {:error, message} -> {:halt, fail(module, index, message)}
      end
    end)
  end

  defp verify_index(%{name: name, tokens: tokens, weights: weights}, by_name, skip, sensitive) do
    if tokens == weights do
      {:error,
       "sparse_vector_index #{inspect(name)} must use DISTINCT `tokens` and `weights` attributes " <>
         "(both were #{inspect(tokens)})."}
    else
      with :ok <- verify_attr(name, :tokens, tokens, by_name, skip, sensitive) do
        verify_attr(name, :weights, weights, by_name, skip, sensitive)
      end
    end
  end

  defp verify_attr(name, slot, attr_name, by_name, skip, sensitive) do
    prefix = "sparse_vector_index #{inspect(name)} #{slot} #{inspect(attr_name)}"

    cond do
      not Map.has_key?(by_name, attr_name) ->
        {:error, "#{prefix} is not a declared attribute (a typo indexes nothing)."}

      attr_name in skip ->
        {:error,
         "#{prefix} is in `skip`, so it is never stored as an ArcadeDB property — a sparse index " <>
           "over it would target nothing."}

      attr_name in sensitive ->
        {:error,
         "#{prefix} is `sensitive`, so it must be encrypted-binary (Rule 3) and cannot be a " <>
           "plaintext numeric-array sparse-index component."}

      not array_typed?(Map.fetch!(by_name, attr_name)) ->
        {:error,
         "#{prefix} is not array-typed; a sparse index requires array attributes " <>
           "(tokens `{:array, :integer}`, weights `{:array, :float}`)."}

      true ->
        :ok
    end
  end

  # Best-effort array-shape check. Ash normalizes `{:array, :integer}` to `{:array, Ash.Type.Integer}`;
  # the outer tuple match holds regardless of inner normalization.
  defp array_typed?(%{type: {:array, _}}), do: true
  defp array_typed?(_attr), do: false

  defp fail(module, index, message) do
    {:error,
     DslError.exception(
       module: module,
       path: [:arcade, :sparse_vector_index],
       location: Entity.anno(index),
       message: message
     )}
  end
end

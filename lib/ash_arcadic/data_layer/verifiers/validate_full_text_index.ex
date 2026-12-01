# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.DataLayer.Verifiers.ValidateFullTextIndex do
  @moduledoc """
  Verifies that each `full_text_index` has a unique name across all search indexes
  and a non-empty list of distinct, stored, non-sensitive string attributes.
  """

  use Spark.Dsl.Verifier

  alias AshArcadic.{FullTextIndex, SparseVectorIndex, VectorIndex}
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    entities = Verifier.get_entities(dsl_state, [:arcade])
    indexes = Enum.filter(entities, &match?(%FullTextIndex{}, &1))

    if indexes == [], do: :ok, else: verify_indexes(dsl_state, indexes, entities)
  end

  defp verify_indexes(dsl_state, indexes, entities) do
    module = Verifier.get_persisted(dsl_state, :module)
    attrs = dsl_state |> Verifier.get_entities([:attributes]) |> Map.new(&{&1.name, &1})
    skip = Verifier.get_option(dsl_state, [:arcade], :skip, [])
    sensitive = Verifier.get_option(dsl_state, [:arcade], :sensitive, [])

    names =
      entities
      |> Enum.filter(
        &(is_struct(&1, FullTextIndex) or is_struct(&1, SparseVectorIndex) or
            is_struct(&1, VectorIndex))
      )
      |> Enum.frequencies_by(& &1.name)

    Enum.reduce_while(indexes, :ok, fn index, :ok ->
      case verify_index(index, names, attrs, skip, sensitive) do
        :ok -> {:cont, :ok}
        {:error, message} -> {:halt, fail(module, message)}
      end
    end)
  end

  defp verify_index(%{name: name, properties: properties}, names, attrs, skip, sensitive) do
    prefix = "full_text_index #{inspect(name)}"

    cond do
      Map.fetch!(names, name) > 1 ->
        {:error, "#{prefix} has a duplicate name; index names must be unique across all kinds."}

      properties == [] ->
        {:error, "#{prefix} requires at least one property."}

      Enum.uniq(properties) != properties ->
        {:error, "#{prefix} must use distinct properties."}

      true ->
        verify_properties(properties, prefix, attrs, skip, sensitive)
    end
  end

  defp verify_properties(properties, prefix, attrs, skip, sensitive) do
    Enum.find_value(properties, :ok, fn property ->
      case verify_property(property, attrs[property], skip, sensitive) do
        :ok -> nil
        {:error, reason} -> {:error, "#{prefix} property #{inspect(property)} #{reason}"}
      end
    end)
  end

  defp verify_property(property, attr, skip, sensitive) do
    cond do
      is_nil(attr) ->
        {:error, "is not a declared attribute."}

      property in skip ->
        {:error, "is in `skip`, so it is never stored as an ArcadeDB property."}

      property in sensitive ->
        {:error, "is `sensitive` and cannot be indexed as plaintext."}

      attr.type not in [Ash.Type.String, Ash.Type.CiString] ->
        {:error, "must have type `:string` or `:ci_string`."}

      true ->
        :ok
    end
  end

  defp fail(module, message) do
    {:error,
     DslError.exception(module: module, path: [:arcade, :full_text_index], message: message)}
  end
end

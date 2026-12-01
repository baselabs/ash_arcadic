# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant.Info do
  @moduledoc "Reads the mirror configuration declared through `AshArcadic.Replicant`."
  use Spark.InfoGenerator, extension: AshArcadic.Replicant, sections: [:replicant]

  @doc "The declared PostgreSQL source table for the resource."
  @spec source_table(Ash.Resource.t()) :: String.t()
  def source_table(resource), do: replicant_source_table!(resource)

  @doc "The declared PostgreSQL source schema, or \"public\"."
  @spec source_schema(Ash.Resource.t()) :: String.t()
  def source_schema(resource), do: replicant_source_schema!(resource)

  @doc "The source column carrying the tenant, else `nil` when undeclared."
  @spec tenant_attribute(Ash.Resource.t()) :: atom() | nil
  def tenant_attribute(resource) do
    case replicant_tenant_attribute(resource) do
      {:ok, attribute} -> attribute
      :error -> nil
    end
  end

  @doc "Source columns excluded from the mirror write, else `[]` when undeclared."
  @spec skip(Ash.Resource.t()) :: [atom()]
  def skip(resource), do: replicant_skip!(resource)

  @doc "The upstream TRUNCATE policy: `:halt` (default, fail-closed) or `:mirror`."
  @spec on_truncate(Ash.Resource.t()) :: :halt | :mirror
  def on_truncate(resource), do: replicant_on_truncate!(resource)
end

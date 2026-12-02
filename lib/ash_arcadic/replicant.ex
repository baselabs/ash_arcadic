# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

defmodule AshArcadic.Replicant do
  @moduledoc """
  Declares an AshArcadic resource as a PostgreSQL change data capture mirror.
  If you configure a mirror, add this extension to the graph resource and name
  its source table.

      use Ash.Resource,
        domain: MyApp.Domain,
        data_layer: AshArcadic.DataLayer,
        extensions: [AshArcadic.Replicant]

      replicant do
        source_table "orders"
        tenant_attribute :org_id
        skip [:internal_notes]
      end
  """

  @replicant %Spark.Dsl.Section{
    name: :replicant,
    describe:
      "Marks a host graph resource as a `replicant` CDC mirror target and declares its " <>
        "Postgres source mapping and per-resource policies.",
    schema: [
      source_schema: [
        type: :string,
        default: "public",
        doc: "PostgreSQL source schema name."
      ],
      source_table: [
        type: :string,
        required: true,
        doc: "PostgreSQL source table name. Declare it explicitly."
      ],
      tenant_attribute: [
        type: :atom,
        doc:
          "Source column carrying the tenant. Use `REPLICA IDENTITY FULL` on the source table so deletes and identity changes carry the old tenant."
      ],
      skip: [
        type: {:wrap_list, :atom},
        default: [],
        doc:
          "Source columns excluded from the mirror write. Keep all primary-key columns in the projection."
      ],
      on_truncate: [
        type: {:one_of, [:halt, :mirror]},
        default: :halt,
        doc:
          "Policy for a source truncation. Use `:halt` to roll back or `:mirror` to delete the mirror label in the transaction."
      ]
    ]
  }

  use Spark.Dsl.Extension,
    sections: [@replicant],
    verifiers: [
      AshArcadic.Replicant.Verifiers.ValidateSingleDbTenancy,
      AshArcadic.Replicant.Verifiers.ValidateWriteActionsAuthorized,
      AshArcadic.Replicant.Verifiers.ValidatePrimaryKeyNotSensitive,
      AshArcadic.Replicant.Verifiers.ValidatePrimaryKeyNotSkipped,
      AshArcadic.Replicant.Verifiers.ValidateArcadeDataLayer
    ]
end

# SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
#
# SPDX-License-Identifier: MIT

# Used by `mix format`.
# Lists the `arcade do ... end` (AshArcadic.DataLayer) and `replicant do ... end`
# (AshArcadic.Replicant) DSL section entries so `mix format` leaves them
# unparenthesized and shares them with consumers that `import_deps: [:ash_arcadic]`.
# Regenerate with:
# `mix spark.formatter --extensions AshArcadic.DataLayer,AshArcadic.Replicant`
spark_locals_without_parens = [
  client: 1,
  database: 1,
  destination: 1,
  dimensions: 1,
  direction: 1,
  edge: 1,
  edge: 2,
  external_objects: 1,
  full_text_index: 1,
  full_text_index: 2,
  identity: 1,
  index: 1,
  index: 2,
  label: 1,
  migrate?: 1,
  multiple?: 1,
  name: 1,
  nulls: 1,
  on_truncate: 1,
  properties: 1,
  sensitive: 1,
  similarity: 1,
  skip: 1,
  skip_unique_indexes: 1,
  source_schema: 1,
  source_table: 1,
  sparse_vector_index: 1,
  sparse_vector_index: 2,
  tenant_attribute: 1,
  tenant_database: 1,
  timeout: 1,
  tokens: 1,
  unique?: 1,
  vector_index: 1,
  vector_index: 2,
  weights: 1
]

[
  import_deps: [:ash],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test,scripts}/**/*.{ex,exs}"],
  locals_without_parens: spark_locals_without_parens,
  export: [locals_without_parens: spark_locals_without_parens]
]

<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Ranked search

Use this guide to select an ArcadeDB index and run a ranked search from
an Ash read action. See the [tour](../../tutorials/tour.livemd#ranked-search)
for examples that create and query each index.

## Declare and provision indexes

Declare indexes in the resource's `arcade` block and create the physical
indexes in the host application. Refer to Ash attribute names in the DSL
and their stored property names in the database.

| Search | Declaration | Requirements |
| --- | --- | --- |
| Dense | `vector_index` | A stored, non-sensitive array attribute. Match its declared dimensions and similarity to the physical index. |
| Sparse | `sparse_vector_index` | A stored integer token array and float weight array. Both must be non-sensitive. |
| Full text | `full_text_index` | An ordered list of distinct stored, non-sensitive string attributes. Declare the backing properties as ArcadeDB `STRING` before creating the index. |

Create sparse indexes before loading data. Existing rows become searchable
after they are rewritten. For full text, match the property order exactly
so ArcadeDB resolves the expected index reference.

## Prepare the read action

Attach `AshArcadic.Preparations.VectorSearch` to an Ash read action. For a single index,
set `index:` to its logical name. The action supplies `k` and the
arguments for its search kind.

| Kind | Arguments besides `k` | Result metadata | Optional tuning |
| --- | --- | --- | --- |
| `:dense` (default) | `:query_vector` | `:vector_distance`, lowest first | `:ef_search`, `:max_distance` |
| `:sparse` | `:query_tokens`, `:query_weights` | `:vector_score`, highest first | `:group_by`, `:group_size` |
| `:fulltext` | `:text_query` | `:vector_score` (BM25), highest first | |
| `:hybrid` | Arguments required by its arms | `:vector_score`, highest first | `:fusion`, `:weights`, `:group_by`, `:group_size` |

For hybrid search, set `arms:` to at least two tuples of kind and
declared index name. For example, `{:fulltext, :document_text}` uses the
ordered properties of the `:document_text` declaration. One `k`
bounds each arm and the fused result. Fusion supports `:rrf` (default),
`:dbsf`, and `:linear`.

## Search within a tenant

With context tenancy, search runs inside the tenant database. With
attribute tenancy, the data layer builds a candidate set from tenant,
caller, and policy filters. The same set scopes every hybrid arm.

For a global search on an attribute-tenant resource, the Ash action or
resource must allow a read without a tenant and the preparation must set
`allow_global?: true`. Context tenancy has no global search target.

The attribute-tenant candidate limit is `10_000` by default. Set a
positive integer with `config :ash_arcadic, :max_vector_candidates, 10_000`.
The data layer rejects an oversized set before ranking and never truncates
it. See [Tune storage and indexing](../../how-to/performance.md#bound-ranked-search-candidates)
for how to size the limit.

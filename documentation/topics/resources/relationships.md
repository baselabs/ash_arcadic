<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Relationships and traversal

Use this guide to choose between property-based Ash relationships and native
graph edges, and to understand authorization on each kind of load.

## Property relationships

`belongs_to`, `has_many`, `has_one`, and `many_to_many` use foreign-key
properties. Ash batches the loads. Index the corresponding stored properties
for large associations. Keep join keys out of the `sensitive` list on both sides.
The verifier checks local keys, so declare the inverse `belongs_to` where the
foreign key lives.

Load an authorized destination or read it directly to filter its fields. Ash
rewrites some relationship predicates as separate reads without destination
authorization, so this data layer rejects those predicates when the
destination has an authorizer. Filtering across manual or many-to-many
relationships is unsupported. Loading and relationship aggregates still work.

Ash decomposes related `exists` expressions into flat reads before the data
layer sees the relationship. Avoid related `exists` as a boundary for an
authorizer-protected destination. Query the destination through an authorized
read action.

## Traverse edges

Set a relationship's `manual` option to
`AshArcadic.ManualRelationships.Traverse`. Supply `edge_label` and
`max_depth`. The defaults are `min_depth: 1`, `direction: :outgoing`, and
`scope_edges: true`. Set direction to `:incoming` or `:both` as needed.
The destination must have a single primary-key attribute.

Traversal scopes paths by tenant, then authorizes every hop before reading
the destinations with the caller's filter, sort, and field policies. A
destination survives if at least one complete path is authorized. Paths
through intermediates on a different resource with a different policy are
rejected. Caller filters affect returned destinations only.

Attribute-scoped traversals require compatible discriminator names and values
at both ends. Keep edge scoping enabled when edges carry the tenant property.
An unstamped edge is excluded. For externally written edges without that
property, `scope_edges: false` uses node-only scoping. Context-scoped
traversals stay in the tenant database.

Use static `per_source_limit` and `per_source_offset` on a to-many traversal
to slice its authorized, sorted destinations. Ash rejects dynamic limits and
offsets on manual loads. The slice occurs after the reads and does not bound
how many records the reads fetch.

## Traversal aggregates

Declare aggregates over one traversal relationship and load them inline
with the source records. The data layer folds the deduplicated, authorized
destinations in Elixir with the caller's actor and tenant. This path supports
`include_nil?` on `list` and `first`. Compose authorized reads for a longer
relationship path. See [Aggregates](../queries/reads.md#aggregates) for
storage restrictions.

## Write edges

Declare an `edge` in the `arcade` block and use
`AshArcadic.Changes.CreateEdge` or `AshArcadic.Changes.DestroyEdge` on an
action. Set `require_atomic? false` for an update with the change. The
`to:` option names a declared argument carrying one destination primary
key or a list. A nil or empty argument leaves edges unchanged.

Edge properties come from same-named declared action arguments. Give an
argument whose name matches a sensitive attribute a binary storage type and
supply ciphertext. Each endpoint uses its own tenant discriminator and
serialization. The source discriminator is stamped on the edge when the
source uses attribute tenancy.

The default edge uses `MERGE` for one edge per endpoint pair and label.
Set `multiple? true` to create a parallel edge per write. Declare
`identity` over edge properties to distinguish keyed parallel edges by
their declared values. Both edge changes require non-nil same-named
arguments for each identity property. A keyed `:both` declaration
writes and deletes the outgoing placement.

On a transactional action, `replace?: true` on `CreateEdge` moves one
keyed edge to the action's record and a single destination. Ambiguous
matches fail without relocating the edge. A reader scanning across pages
can see a mixed state as ArcadeDB publishes a multi-page commit.

See the [tour](../../tutorials/tour.livemd#graph-edges-and-traversal)
for a complete edge declaration and action.

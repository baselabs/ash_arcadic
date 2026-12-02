<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Reads and expressions

Use this guide to choose filters, sorts, aggregates, and pagination for an
Ash read action backed by ArcadeDB.

## Filter and sort

Use stored attributes with comparison, membership, null, and Boolean
operators. Compound expressions support arithmetic, concatenation, conditional
expressions, and selected string functions. Use flat string expressions.
Ash raises on some string-function calls over relationship paths. The
[relationship guide](../resources/relationships.md#property-relationships)
covers related-field filters and authorization.

`contains`, `string_starts_with`, and `string_ends_with` use case-sensitive
ArcadeDB predicates, including on `:ci_string` attributes.

Use `like(field, pattern)` for case-sensitive matching and
`ilike(field, pattern)` for Unicode case-insensitive matching over stored
`:string` and `:ci_string` attributes. Pass a string literal or an
interpolated string value. The pattern matches the whole value. `%` matches
zero or more characters, and `_` matches one Unicode code point. Both can
match a newline.

A backslash quotes the next character. Use `\%`, `\_`, or `\\` in the
pattern to match a literal percent sign, underscore, or backslash. A final
unpaired backslash, a field used as the pattern, and sensitive or skipped
fields are rejected.

Temporal comparisons convert stored and parameter values to the native
ArcadeDB temporal type. Compound expressions on the temporal side of the
comparison are unsupported. Decimal storage preserves exact values as text.
Use integer minor units when money needs numeric range comparisons or sort.

Order by stored integers, floats, booleans, strings, UUIDs, dates, or datetime
and time values. Binary, decimal, and composite storage is unordered for
AshArcadic sorts. Use Ash's nil-placement sort qualifiers where needed.

## Page results

Enable keyset or offset pagination on the Ash read action. Keyset pages and
`Ash.stream!` use cursor filters with a primary-key tiebreaker.
`page: [count: true]` returns the count within the query's tenant scope.
Stream to bound memory. Index the sort properties to avoid repeated scans.

Use a keyset cursor from the same query and sort. Ash can include the decoded
cursor in an `InvalidKeyset` error, so avoid logging that error verbatim.
Sort by an attribute the actor can read. A field policy can redact a sort
value before Ash builds the cursor for the next page.

## Distinct and combinations

Use `Ash.Query.distinct/2` on stored, non-sensitive fields to select one
record per group. `Ash.Query.distinct_sort/2` selects the representative and
falls back to the query sort when absent. Without a sort, the representative
is unspecified. A limit applies after grouping, so filter narrowly to bound
the database working set. Counts and aggregates fold the representatives.

`Ash.Query.combination_of/2` supports `:base` as the first branch and
`:union`, `:union_all`, `:intersect`, and `:except` after it. Combination
queries return whole records and use primary keys as set keys. An unpaged
union runs as one statement. Intersection, difference, and branches with
limit or offset use separate branch reads and fold in memory. They can
observe different states under concurrent writes.

Keep each branch within the same tenant database for context tenancy.
Attribute tenancy scopes every branch. A union after a union-all preserves
duplicates already accumulated. Distinct over combination results uses an
unspecified representative.

Use flat branch queries without calculations. In-memory combinations also
reject outer calculation sorts and lazy expression filters. Read and fold
combination results in the application. Ash's standalone aggregate path
drops the combination, and combination reads do not support inline aggregate
or calculation loads.

## Expression calculations

Ash evaluates loaded expression calculations over the returned records.
AshArcadic translates the same supported expressions to Cypher for filters
and sorts. Use stored, non-sensitive attributes from the current resource.

Supported expressions include arithmetic, concatenation, comparisons,
`and`/`or`/`not`, `if`/`cond`, `is_nil`, `string_downcase`,
`string_length`, `length`, `string_trim`, one-argument `round`, and
the literal-text match functions above. Filters and sorts pushed to Cypher
can also use `like` and `ilike` with literal patterns. Expressions over related
attributes are rejected. Respect field policies when making a derived value
filterable.

Use the natural declared type for the expression. Loading casts the
calculated value, while pushed filters and sorts evaluate the Cypher
expression directly. For parity on negative half-integer rounding and
division by zero, use a module calculation. Use a module calculation for
derived values over application-encrypted attributes.

## Aggregates

Query aggregates support count, sum, average, minimum, maximum, first,
list, and existence. Per-aggregate filters narrow the tenant-scoped query.
Custom kinds and flat inline field aggregates are unsupported. For
relationship aggregates, load through Ash. See [Traversal aggregates](../resources/relationships.md#traversal-aggregates)
for native graph edges.

Sum and average require integer or float storage. Minimum, maximum, and
first require orderable storage. List rejects binary storage. The flat
aggregate path rejects `include_nil?: true` on list and first. Empty sets
use the Ash default for the kind, or the supplied aggregate default.

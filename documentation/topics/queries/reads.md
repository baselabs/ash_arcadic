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
comparison are unsupported.

Order by stored integers, floats, decimals, booleans, strings, UUIDs, dates,
or datetime and time values. Binary and composite storage is unordered for
AshArcadic sorts. Use Ash's nil-placement sort qualifiers where needed.

### Scalar Decimal storage

Stored scalar decimals support numeric equality, inequality, membership, range
comparisons, sorting, keysets, distinct grouping, and exact minimum, maximum,
and first aggregates. The unique index and upsert identity for a decimal
property treat numerically equal inputs as the same key.

A round trip canonicalizes display scale and zero sign. For example,
`12.340` reads as `12.34`, `1E+2` reads as `100`, and `-0.00` reads as
`0`. Use a separate attribute if the display scale carries meaning. Decimal
keys are opaque to raw ArcadeDB tools. Use AshArcadic to write, filter, and
decode them. A bound raw decimal spelling differs from the stored key.
Arrays, maps, and terms keep their existing storage representations.

AshArcadic refuses decimal sum and average and excludes decimal operands
from Cypher arithmetic and general functions, including string functions.
Treat the keys as opaque in raw SQL and Cypher as well. Computed atomic
assignments to decimal properties are unsupported. Typed literal atomic
assignments use the same encoder as other writes.

#### Stored key grammar

The ASCII key starts with `!`, followed by `0` for negative values, `1`
for zero, or `2` for positive values. Zero has no suffix. A nonzero
suffix encodes the adjusted base-ten exponent followed by the coefficient
digits without leading or trailing zeroes and a final `/`. The adjusted
exponent is the Decimal exponent plus its original coefficient digit count
minus one.

The exponent has a `0` tag for negative and a `1` tag for nonnegative.
After the tag, encode its absolute value as one `1` per magnitude digit,
a `0` separator, and the magnitude digits. For a negative exponent, reflect
each character after the exponent tag by subtracting its ASCII code from
105. For a negative decimal, reflect the entire suffix the same way, including
its exponent tag and terminator. For example, `1` has key `!211001/`.

The decimal codec bounds the number of zeroes expanded into an integer
coefficient at 6,178. ArcadeDB's property, request, and index page limits
also apply to the encoded value. Legacy spellings use `-?[0-9]+(\.[0-9]+)?`
over the entire value. See [Migrate scalar decimals](../../how-to/upgrading.md#migrate-scalar-decimals)
before upgrading a populated database.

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
`and`/`or`/`not`, `if`/`cond`, `is_nil`, `string_downcase`, `string_length`,
`length`, `string_trim`, and one-argument `round`. Cypher filters and sorts
also support the text match functions in [Filter and sort](#filter-and-sort).

Expressions can reference attributes of the current resource. Respect field
policies when making a derived value filterable.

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

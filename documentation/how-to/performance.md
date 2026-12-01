<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Tune storage and indexing

Use these steps when concurrent writes contend on an ArcadeDB vertex type
or when filters, pagination, or ranked searches read too much data.
Apply schema changes through the host application.

## Reduce write contention

Create high-write vertex types with enough buckets for the expected
concurrency. ArcadeDB supports up to 32 buckets per vertex type.
Choose the count when creating the type, before loading data.

```sql
CREATE VERTEX TYPE Event BUCKETS 16
```

Buckets distribute writes across storage files. Inspect the bulk action
result for partial failures and use the [bulk write contract](../topics/queries/writes.md#bulk-actions)
to distinguish statement retries from session conflicts.

## Index filtered and sorted properties

Declare a physical property before indexing it. Index frequently filtered
properties, relationship keys, and keyset sort properties. Use the
attribute's stored name when it has a `source:` override.

```sql
CREATE PROPERTY Person.email STRING
CREATE INDEX ON Person(email) NOTUNIQUE
```

Use ArcadeDB's `EXPLAIN` to check that the expected index serves the
query. To enforce uniqueness for concurrent upserts, index the full
identity, including the tenant discriminator for attribute tenancy.
See [Ranked search](../topics/queries/ranked-search.md#declare-and-provision-indexes)
for full-text and vector index creation.

## Bound ranked search candidates

Measure candidate counts with the [candidate-count event](../topics/operations/telemetry.md#direct-events).
Reduce the candidate set with a narrower read filter when possible.
If the workload needs a larger candidate set, size the configured
limit against observed counts and resource usage. Context tenancy
uses a separate database and avoids materializing a tenant candidate
set for unfiltered searches.

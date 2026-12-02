<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Multitenancy and sensitive data

Use this guide when defining tenant isolation or storing sensitive attributes
on an AshArcadic resource. Declare the tenant strategy with Ash's
`multitenancy` block.

## Attribute tenancy

Attribute tenancy places tenant rows in a shared database. Use the declared
attribute name in Ash and index its physical property in ArcadeDB. Treat
the discriminator as immutable.

Generated schema indexes enforce primary-key uniqueness across the shared database
using the stored primary-key fields. The data layer includes the discriminator in the
upsert identity so it only matches rows in the caller's tenant. ArcadeDB rejects a create
or upsert that would reuse another tenant's primary key. Over HTTP, Ash reports this as
an invalid change. Generated indexes for declared Ash identities include the discriminator
unless they set `all_tenants?: true`.
See [Upgrade primary-key indexes](../../how-to/generate-migrations.md#upgrade-primary-key-indexes-for-attribute-tenancy).

Pass the tenant on operations that require it. Traversal scopes every node
and, by default, every edge in the path. See [Relationships and traversal](relationships.md).
Ranked searches compose tenant scoping with caller and policy filters. See
[Ranked search](../queries/ranked-search.md#search-within-a-tenant) for the global
search opt-in.

## Context tenancy

Context tenancy uses one ArcadeDB database per tenant. The default name
prefixes identifier-safe tenant strings with `t_`. Other strings use lowercase
base32 with a `g` prefix, within the database identifier length limit. Use
`tenant_database {Module, :function, []}` to supply a different name. The
callback receives the tenant before the supplied arguments. Provide a custom
mapping for tenants that stringify to the same value. Return a valid
ArcadeDB identifier. Derive opaque names when tenant identifiers should
remain private from database operators.

Generated indexes enforce uniqueness within each database. A missing or blank
tenant stops the action before a query runs. Use a separate transaction for each database.

## Sensitive attributes

List sensitive fields in `arcade do sensitive [...] end`. Use a binary storage
type and encrypt values before storing them, or exclude the attribute through
`skip`. The verifier checks the storage type. The host owns encryption and
authorization. The tenant discriminator and relationship join keys cannot be
sensitive.

Value comparisons on sensitive fields are rejected. Null checks are allowed
and reveal whether a value exists. Apply an Ash field or action policy if the
presence of a value is sensitive.

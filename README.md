<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# AshArcadic

[![CI](https://github.com/baselabs/ash_arcadic/actions/workflows/ci.yml/badge.svg)](https://github.com/baselabs/ash_arcadic/actions/workflows/ci.yml)
[![Hex version](https://img.shields.io/hexpm/v/ash_arcadic.svg)](https://hex.pm/packages/ash_arcadic)
[![HexDocs](https://img.shields.io/badge/docs-HexDocs-purple)](https://hexdocs.pm/ash_arcadic)
[![REUSE status](https://api.reuse.software/badge/github.com/baselabs/ash_arcadic)](https://api.reuse.software/info/github.com/baselabs/ash_arcadic)
[![License: MIT](https://img.shields.io/hexpm/l/ash_arcadic.svg)](LICENSE)

AshArcadic is the [Ash Framework](https://hexdocs.pm/ash) data layer for
[ArcadeDB](https://arcadedb.com). Use it in an Elixir application to model
graph records as Ash resources and work with them through Ash actions.

- Bind query values as parameters and validate graph identifiers before using them in queries.
- Scope reads, writes, and graph traversals to the declared tenant.
- Require binary storage for sensitive attributes that the application persists.
- Commit PostgreSQL mirror writes and their checkpoint together when using the optional CDC sink.

## Installation

Run this in your Ash application with Igniter installed. The installer
creates a graph client and configures Ash setup aliases.

```console
mix igniter.install ash_arcadic
```

## Example

Use an existing ArcadeDB database. Set `ARCADEDB_URL`, `ARCADEDB_DATABASE`,
`ARCADEDB_USERNAME`, and `ARCADEDB_PASSWORD` in the application's
environment. Define a resource and domain using the generated
`MyApp.GraphClient`, replacing `MyApp` with your application's module prefix.

```elixir
defmodule MyApp.Document do
  use Ash.Resource, domain: MyApp.Graph, data_layer: AshArcadic.DataLayer

  arcade do
    client MyApp.GraphClient
    label :Document
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, allow_nil?: false
  end

  actions do
    default_accept [:title]
    defaults [:create, :read]
  end
end

defmodule MyApp.Graph do
  use Ash.Domain

  resources do
    resource MyApp.Document
  end
end
```

Register `MyApp.Graph` in your application's `:ash_domains` config.
Generate and apply the schema, then start IEx from the project directory.

```console
mix ash.codegen create_documents
mix ash.migrate
iex -S mix
```

```elixir
Ash.create!(MyApp.Document, %{title: "Field notes"})
Ash.read!(MyApp.Document)
```

## Tutorials

- [Tour AshArcadic in Livebook](documentation/tutorials/tour.livemd)

## Topics

- [Resources and connections](documentation/topics/resources/resources.md)
- [Multitenancy and sensitive data](documentation/topics/resources/multitenancy.md)
- [Relationships and traversal](documentation/topics/resources/relationships.md)
- [Reads and expressions](documentation/topics/queries/reads.md)
- [Writes and transactions](documentation/topics/queries/writes.md)
- [Ranked search](documentation/topics/queries/ranked-search.md)
- [PostgreSQL change data capture](documentation/topics/replication/cdc.md)
- [Telemetry events](documentation/topics/operations/telemetry.md)

## How-to

- [Generate and run migrations](documentation/how-to/generate-migrations.md)
- [Troubleshoot an operation](documentation/how-to/troubleshooting.md)
- [Tune storage and indexing](documentation/how-to/performance.md)
- [Upgrade AshArcadic](documentation/how-to/upgrading.md)
- [Verify release archives](documentation/how-to/verify-release.md)

## Reference

- [Data layer DSL](documentation/dsls/DSL-AshArcadic.DataLayer.md)
- [CDC resource DSL](documentation/dsls/DSL-AshArcadic.Replicant.md)

## Compatibility

See [Compatibility](documentation/topics/about-ash-arcadic/compatibility.md) for supported versions.

## License

[MIT](LICENSE).

<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Contributing to AshArcadic

Use this guide to prepare a contribution and run the checks that qualify
changes to AshArcadic.

## Prerequisites

Use the toolchain in `.tool-versions`. The first Elixir and Erlang
versions form the default lane. See [Compatibility](documentation/topics/about-ash-arcadic/compatibility.md)
for the supported toolchains and database baseline.

## Build and test

1. Branch from `main` and make the change. Update `CHANGELOG.md` under
   `[Unreleased]` when behavior, dependencies, or contracts change.
2. Push the work branch. Quick runs the same edit gate as qualification
   on GitHub-hosted runners. After the gate passes, Quick compiles with
   warnings as errors and runs the covering tests against pinned ArcadeDB.
3. Open a pull request against `main` after the quick workflow passes.
   A maintainer lands accepted commits through qualification on
   `kci/<full sha>`. The `qualified` job must succeed before `main` moves.

The edit gate checks the toolchain and database image declarations, the
lockfile and dependency audits, formatting, source lint, SPDX licensing,
and install snippets. It checks the Hex package declaration against
the files and metadata Hex would ship, and passes the notebook list
to integration. `.github/covering.toml` declares the gate commands in
order.

### Qualification-only checks

- Spark cheat-sheet and formatter freshness, ExDoc with warnings as
  errors, and Dialyzer use compiled modules to prove the generated
  reference, documentation links, and types across the library.
- The full unit and integration suites exercise pinned ArcadeDB on
  every supported Elixir/OTP lane. Each lane compiles the dependency
  tree that its Elixir version supports.
- Compilation and unit tests with every optional dependency removed
  prove that a minimal consumer works even on the default toolchain.
- Execution of every shipped Livebook on the default toolchain proves
  the packaged examples against pinned ArcadeDB.
- Hex archive qualification builds the release package and docs,
  checks their contents against the commit, and compiles a consumer of
  the unpacked package. The reproducibility job compares an independent
  rebuild with the qualified package byte for byte.

## Documentation

Keep user guides under `documentation/` and consumer rules in
`usage-rules.md`. Regenerate the DSL reference when extension
declarations or their docs change.

```console
mix spark.cheat_sheets --extensions AshArcadic.DataLayer,AshArcadic.Replicant
```

Give authored files an SPDX header. Keep the license sidecars for
generated DSL reference files.

## Versioning and deprecations

Follow [Semantic Versioning](https://semver.org) for the documented DSL,
public modules, telemetry, and application configuration. Deprecate a
public form in a minor release before removing it in a later major
release. Keep the deprecated form working through at least one minor
release cycle. Use `@deprecated` to name the replacement and the release
that deprecates it. Keep warning text free of application data.

## Code of conduct and license

Follow the [Contributor Covenant](CODE_OF_CONDUCT.md). Contributions
are licensed under the [MIT License](LICENSE).

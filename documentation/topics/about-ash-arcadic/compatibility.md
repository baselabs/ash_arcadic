<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# Compatibility

Use this table to select the toolchain, database, and runtime dependencies for
an AshArcadic application. Package requirements describe what Mix accepts.
The toolchain and ArcadeDB rows identify the combinations CI exercises.

| Dependency | Range | Floor | Reason |
| --- | --- | --- | --- |
| Elixir | `~> 1.18` | 1.18.0 declared, 1.18.3 tested | The floor runs without CDC. The default lane uses Elixir 1.20.3 and includes CDC. |
| Erlang/OTP | OTP 27 and 29 tested | 27.3 tested | Each lane uses the OTP major paired with its Elixir build. The default lane uses 29.0.5. |
| ArcadeDB | 26.11.1 pinned, `latest` in the canary | 26.11.1 qualification baseline | The pinned server qualifies the live suite and notebooks. The floating image detects changes in server behavior. |
| `ash` | `>= 3.38.1 and < 4.0.0-0` | 3.38.1 | Includes keyset and keyword input validation fixes. [GHSA-m5v6-3qwf-6w9r](https://github.com/advisories/GHSA-m5v6-3qwf-6w9r), [GHSA-rwmx-99mc-qr2x](https://github.com/advisories/GHSA-rwmx-99mc-qr2x) |
| `arcadic` | `>= 2.1.0 and < 4.0.0-0` | 2.1.0 declared, 3.0.0 locked | Provides candidate-scoped and composite full-text searches. Release 3.0 changed only its migrator, which AshArcadic does not call. |
| `spark` | `>= 2.3.3 and < 3.0.0-0` | 2.3.3 declared, 2.7.6 through the minimum Ash release | Defines and validates the resource DSL. |
| `splode` | `~> 0.3` | 0.3.0 | Defines structured errors. |
| `jason` | `~> 1.4` | 1.4.0 | Encodes and decodes graph properties. |
| `telemetry` | `~> 1.0` | 1.0.0 declared, 1.1.0 through the minimum Ash release | Emits data-layer spans and CDC events. |
| `simple_sat` | `~> 0.1` | 0.1.0 declared, 0.1.1 through the minimum Ash release | Provides the SAT solver for Ash policy authorization. |
| `replicant` (optional) | `>= 1.6.0 and < 3.0.0-0` | 1.6.0 | Supplies the PostgreSQL replication stream. The minimum release and the locked release both require Elixir `~> 1.20.3`. |
| `db_connection` (optional) | `>= 2.10.3 and < 3.0.0-0` | 2.10.3 | Constrains resolution when present, including through Replicant's Postgrex dependency. [GHSA-gmmq-fw75-wq46](https://github.com/advisories/GHSA-gmmq-fw75-wq46) |
| PostgreSQL (with Replicant 2) | 15 through 19 | 15 | Replicant checks the source server version before starting replication. |

See the [CDC guide](../replication/cdc.md) for optional dependency setup and the
[upgrade guide](../../how-to/upgrading.md) for migration steps.

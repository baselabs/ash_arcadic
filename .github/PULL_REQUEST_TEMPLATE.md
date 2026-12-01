<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

## What

One or two paragraphs: what this PR changes and why.

## Verification

Share the quick workflow result. The qualification workflow runs the full `mix check`
static checks, Dialyzer, and the live test suite in GitHub CI.

- [ ] Quick workflow passes for this branch, including the selected `mix check`
      tools and covering tests against live ArcadeDB
- [ ] New behavior has a test you watched FAIL for the right reason first
      (red-before-green, or a mutation red-proof for an existing contract)

## Docs

- [ ] `CHANGELOG.md` under `[Unreleased]`
- [ ] README / usage-rules / troubleshooting / livebook updated if the
      consumer surface changed
- [ ] Generated DSL docs refreshed (`mix spark.cheat_sheets`) if the DSL moved

## Security posture

If this touches values on the wire, errors, logs, telemetry, or tenancy:
confirm the value-free boundary holds (no property values, PKs, tenant-derived
names, or Cypher in any error/log/telemetry surface) — see AGENTS.md Critical
Rules.

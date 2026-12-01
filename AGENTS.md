<!--
SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC

SPDX-License-Identifier: MIT
-->

# AshArcadic contributor agent guide

Follow these rules when changing AshArcadic. Read the user-facing
[guides](README.md) for the product contract and
[Contributing](CONTRIBUTING.md) for the contributor workflow.

## Architecture

AshArcadic implements `Ash.DataLayer` as a Spark DSL extension. Keep tenancy,
sensitive-attribute verification, and query compilation in the data layer.
Use the tenant-blind `arcadic` client for transport. Keep the optional CDC
implementation behind its existing Replicant compile gate.

## Critical rules

1. Bind every value as a Cypher parameter. Validate labels, database names,
   and property names before using them in statement text.
2. Fail closed when an operation requires a tenant and none is available.
   Attribute-scoped traversal checks each node and, by default, each edge.
3. Require binary storage for sensitive attributes unless skipped. The
   tenant discriminator cannot be sensitive. The host encrypts values.
4. Keep exception, log, and telemetry data structural. Redact property
   values, primary keys, tenant-derived names, and Cypher before passing
   failures to Ash.
5. Use ArcadeDB's native `MERGE` for upserts. Preserve the documented
   concurrency and uniqueness behavior.
6. Use Arcadic for transport and sessions. Keep HTTP and protocol logic
   at the client boundary.

## Build and test

Make the change, run the tests that cover it, and commit with named paths. Nobody pushes
`main`. A commit lands through one CI run on `kci/<full sha>`; that workflow's final
`qualified` job is the verdict, and `main` moves to the commit only after `qualified` succeeds.
If it goes red, fix forward in a new commit. Compatibility checks test the host dependency
set supported by each lane's Elixir, including a replicant-free host on the floor.

The tests that cover a change run in the quick workflow (`.github/workflows/quick.yml`), not
on a workstation. Push the work branch (any name except `main` and `kci/*`) and read that
branch's quick run once it has finished, about four minutes after the push; do not watch
or poll it. It runs `mix check` for formatting, compilation with warnings as errors,
and strict Credo, then runs the covering tests against a live ArcadeDB.
`scripts/quick_tests.exs` selects every changed test file and every test file that names a
module from a changed, deleted, or renamed library file or from a library file that depends
on one directly. A change to `mix.exs`, `mix.lock`,
`.tool-versions`, `config/`, the test helper or test support runs the whole suite. A
newer push to the branch cancels the older run. Ask for the landing only when the
branch's latest quick run is green. The quick run is not the verdict, and landing does
not wait for it.

A landing is finished only when its residue is gone, removed in the same step and checked
before it is reported: every branch it used other than `main` (`kci/*`, which
the landing tool deletes itself, plus any `review/*` or topic branch, local and on origin),
every worktree and scratch clone made for it, the scratchpad logs and scripts it wrote, and
anything a test or check left behind (containers and their volumes, databases,
`erl_crash.dump`, PLTs and `doc/` built outside CI). A fork branch and upstream clone made for
an outside pull request go when that pull request merges or closes. `git worktree list`,
`git branch -a` and the scratchpad hold none of the landing's work when it is reported.

The `arcadedb:latest` canary (`.github/workflows/canary.yml`) runs daily and on demand
against the moving upstream image. It never gates a landing: a red canary is upstream drift
to fix before the next deliberate ArcadeDB pin bump.

CI and the canary only restore caches; `.github/workflows/cache-warmer.yml` is the one writer.
On each push, daily and on demand, and only on the default branch, it builds missing caches:
`deps` and `_build` for each Elixir build, and the dialyzer PLT for the default build. A cache's
path or key changes in the warmer and in every restore step together.

Every workflow runs its steps as `bash -eo pipefail` (`defaults: run: shell: bash`), and every
script a job calls is bash with `set -euo pipefail`, so a failure behind a pipe fails its step.
A command whose failure must fail the job is never followed by `|| true` and never feeds a check
through `$(...)` inside `echo` or a `for` list: assign it to a variable first.

`mix check` is the quality command and runs on GitHub-hosted CI on the default toolchain.
The static job runs compilation with warnings as errors, formatting, strict Credo, dependency
audits (unused locks, Hex retirements, and security advisories), Sobelow, Spark's generated
file checks, ExDoc with warnings as errors, and REUSE lint. It runs Dialyzer separately with
the restored PLT. The compatibility lanes run `mix compile --force --warnings-as-errors`,
`mix credo --strict`, and `mix test --warnings-as-errors --include integration` against a
live, digest-pinned ArcadeDB. After fetching locked dependencies, `elixir scripts/ci_host_mode.exs`
reads every locked dependency's own Elixir requirement: an optional dependency whose chain
needs a newer Elixir is removed along with its lock entry in the disposable checkout.
A required dependency that needs a newer Elixir fails the build. Lanes whose Elixir satisfies `replicant` run all CDC tests; the floor
compiles and tests the replicant-free tree. ci.yml's `without-optional` job runs
`ci_host_mode.exs --without-optional` on the default toolchain and compiles
(`--force --warnings-as-errors`) and unit-tests the tree with every optional dependency
removed. CDC test files use the library's
`Code.ensure_loaded?(Replicant.Sink)` gate, with exclusions reported by `test_helper.exs`.
The pinned image is written once, in ci.yml's `integration` job; the
reusable `integration.yml` also runs every notebook shipped in the Hex package, top to
bottom against this checkout and a live server, on the default toolchain. Its notebook list
comes from `mix hex.build --unpack`; a tracked notebook omitted from the package fails CI.
The canary runs both the suite and notebooks against `latest`. The `qualified` job depends
on the reusable workflow, so both must pass. Run the checks that cover your change.
Every job fetches with `mix deps.get --check-locked`, so a `mix.lock` that does not match
`mix.exs` fails CI: commit lock changes with the change that causes them. Only the host
check removes optional dependencies and their lock entries in its disposable checkout.

`.tool-versions` is the only home for Elixir and Erlang versions: the first of each is the
default every workflow runs on, and each further Elixir build, paired with its Erlang by OTP
major, is a compatibility lane. The lowest lane is the supported floor. Change versions there,
never in a workflow.

- A test that fails on every run is a defect: fix it, or quarantine it with a reason, in the
  change that finds it.
- Update `CHANGELOG.md` under `[Unreleased]` when behavior, a dependency or a contract changes;
  other docs only when a contract changes.

Keep shipped notebooks in `documentation/tutorials/` and publish them as ExDoc tutorials.

## CI/CD and releases

CI/CD, the runners, the build machine and releases belong to the infrastructure owner (infra),
for every BaseLabs product. The organization's CI requirements for every product bind this
repository. Re-read them whenever you touch a workflow, a Dockerfile, a release script or a
secret. This file points at them and does not copy them.

- **Your part ends at `main`.** A change lands only through the landing run on `kci/<full sha>`
  (see Build and test). Never release, deploy, publish, tag a version, dispatch a workflow, push an
  image by hand, or handle a release, publish or CI key. When something should go out, send
  infra one message with the repository, full `release_commit`, version, and green
  qualification run. CI uses the pinned shared Hex action to qualify the package declared
  in `.github/hex-packages.json` and retain its package and docs archives for seven days.
  Infra asks the owner and dispatches `.github/workflows/publish.yml` from the default
  branch after the release commit lands with its dated CHANGELOG entry. Pass the original
  `qualification_run` on the first dispatch and each retry to keep the archive bytes fixed.
  The protected upload job checks the stamped changelog and registry state and uploads via
  package-scoped workload identity. Read-back verifies both served archives against the
  same qualification and exports `release-assets` (the served package and docs with
  checksums). Infra tags `baselabs_ash_arcadic-v<version>` and creates the GitHub
  release.
- **You write your own workflow changes; infra reviews them.** Before landing any change to
  `.github/`, a Dockerfile, a release script or anything that touches a secret, send infra the
  branch and head commit and wait for its review. Any CI/CD, runner, build-machine or key
  problem goes to infra, not around it.
- **Where checks run:** this repository is public, so it never uses a self-hosted runner or
  the build machine, and nothing that compiles or tests runs on a maintainer's workstation.
  Its checks run on GitHub-hosted runners. Use the work-branch and qualification routes above.
  A secret never appears on a command line, in a log or in a message; if you see one exposed,
  tell infra where it sits without copying the value. Never list process arguments (no `ps`
  with `args` or `-f`, no `/proc/*/cmdline`).
- **Messages to infra:** one per result, complete enough to act on without a reply. No
  acknowledgements and no status notes.
- Every brief given to a sub-agent carries these same rules.

## Testing

- **Unit** (`test/*_test.exs`): DSL/verifier/compilation tests, no server.
- **Integration** (`test/integration/**`, `@moduletag :integration`) requires a
  live ArcadeDB and skips when `ARCADIC_TEST_URL` is unset. ArcadeDB may not
  tolerate concurrent transactions on one connection, so default integration tests
  to `async: false` until proven otherwise. CI starts a disposable, digest-pinned
  server and sets `ARCADIC_TEST_URL` and `ARCADIC_TEST_PASSWORD` for the live suite.

- **Notebooks** (`documentation/tutorials/**/*.livemd`): run each in its own VM with
  `elixir scripts/run_notebook.exs documentation/tutorials/tour.livemd`. The runner preserves cell bindings
  and aliases, rewrites `:ash_arcadic` to this checkout, and uses its `mix.exs` requirements
  for other declared dependencies; unrelated dependencies stay as written.
  Set `ARCADEDB_URL` and `ARCADEDB_PASSWORD` for a live ArcadeDB; the tour creates and drops
  its own temporary database. It needs only ArcadeDB.

## Docs & lifecycle-artifact policy

Install snippets describe the `@version` release in `mix.exs`; CI checks them against Hex
metadata (or current requirements before publication).

- **Tracked / published:** `AGENTS.md` (there is no `CLAUDE.md`),
  `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, `usage-rules.md`,
  `LICENSE`, and `documentation/` (tutorials, guides, and generated DSL reference).
- Keep the charter, plans, reviews, and handoffs under the ignored `docs/` directory.
  Keep the public repository's roadmap in the ignored `.kimosabe/ROADMAP.md`.

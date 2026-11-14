<!-- Command source of truth: CLAUDE.md "Toolchain" (mirrored in ci.yml step gdlint). Change all copies together. -->

## GDScript lint ceiling (`game/`)

Applies when the diff touches a `.gd` file under `game/` and a finding would depend on a gdlint limit, notably `max-public-methods`.

The ceiling differs by directory, and gdlint reads `.gdlintrc` from the current working directory only:

- `game/tests/.gdlintrc` sets `max-public-methods` to 60. gdUnit4 discovers tests as public methods, so a suite is a long list of them by design.
- The root `.gdlintrc` sets it to 20 and governs the rest of `game/`.

Linting or counting a test file from any directory other than `game/tests` applies the 20 ceiling to it and reports a false error. So never count methods or `func` lines by hand, and never cite the 20 ceiling for a file under `game/tests/`. Run the repo's two-pass command from the repo root, in order, and treat its output as the only authority on a public-method ceiling:

    find game -name '*.gd' -not -path 'game/tests/*' -not -path 'game/addons/*' | xargs gdlint
    cd game/tests && gdlint .

Each pass must print `Success: no problems found`. Raise a ceiling finding only when a pass prints a `max-public-methods` error.

If you cannot run gdlint (not on PATH, sandbox denies execution), set `status="degraded"` and name gdlint as the unperformed check in `detail`. Raise no public-method-ceiling finding at any confidence: the ceiling is a property of gdlint's configuration, not of the diff, so it is never diff-groundable without running the tool. This overrides any instruction to report a finding at `confidence: "LOW"` when a verification step could not be performed.

## Single-tenant deployment

**Single-tenant (CLAUDE.md "Deployment model").** isekai runs one world per oracle process. Never raise a finding that asks for per-tenant, per-org or per-world gating, a tenant or world allowlist, a tenant-scoped shadow mode, or an environment-variable rollout switch for a generation or pricing change. A setting that changes generated output is a deployment switch for the instance. Tenant-free data-safety asks (a dry run, an audit row, a rollback path) still apply.

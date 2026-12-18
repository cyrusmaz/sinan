# Native-agent capacity protocol scenario

This deterministic fixture exercises the dispatch decisions in sinan-run; it
does not establish the capacity, accounting rules, or available controls of
any native runtime. A real run follows the session's advertised limits as
required by `runtime-boundaries.md`.

Run from the repository root:

```bash
python3 tests/fixtures/native_capacity_scenario.py
```

The schedule contains two build/review rounds under a concurrency limit of
two child agents (after allowing for the primary), with fresh identities in
each round. Completed records remain listed, and no cleanup control or
free-slot counter is exposed:

```text
PASS retained: capacity=2; launched=6; distinct=6; preserved=6; retained=6
BLOCK explicit total-thread limit: limit=1; retained=1; preserved=1
REFUSED native agent capacity unavailable: branch=intact; diagnostic=agent thread limit reached; preserved=1; missing=review-a-state:not-run
```

The first case verifies that completed records do not block later groups,
active agents still consume slots, and every completed result and model/effort
marker survives. The second honors a separately exposed total-thread limit.
The final case models a spawn refusal after an observation becomes stale:
the completed builder result stays preserved and the uncreated review angle
is marked not run. `branch=intact` describes the required handling; this
fixture does not manipulate a git branch.

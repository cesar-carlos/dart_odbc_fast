# Documentation (`doc/`)

Start with the [package quick start](../README.md#quick-start-high-level-service)
for a first query or choose a [runnable example](../example/README.md) by workload.

For a code change, use the **[implementation index](Features/README.md)**.
Choose one area and the test closest to the behavior. For unfinished work,
check the [backlog](Features/PENDING_IMPLEMENTATIONS.md) by topic.

## Core

| Document | Owns |
| -------- | ---- |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Dart layers, barrels (`odbc_fast` / `odbc_fast_native`), `ServiceLocator`, sub-interfaces, runners, events |
| [API_SURFACE.md](API_SURFACE.md) | FFI exports, ABI notes, Dart ↔ FFI mapping |
| [CAPABILITIES_v3.md](CAPABILITIES_v3.md) | Engine × capability matrix (XA, BCP, upsert, …) |
| [BUILD.md](BUILD.md) | Build prerequisites, scripts, related-doc links |
| [TESTING.md](TESTING.md) | Test scopes and canonical opt-in env flags |
| [PERFORMANCE.md](PERFORMANCE.md) | Row and columnar reads, usage profiles, concurrency and reproducible benchmarks |

## Notes (contracts & deep dives)

| Document | Owns |
| -------- | ---- |
| [notes/TYPE_MAPPING.md](notes/TYPE_MAPPING.md) | Type / DRT1 / OUT1 / MULT / ref-cursor wire contracts |
| [notes/columnar_protocol_sketch.md](notes/columnar_protocol_sketch.md) | Columnar v2 wire layout |
| [notes/TVP_DESIGN_GATE.md](notes/TVP_DESIGN_GATE.md) | TVP product gate |
| [notes/REF_CURSOR_ORACLE_ROADMAP.md](notes/REF_CURSOR_ORACLE_ROADMAP.md) | Oracle engine path notes (contracts live in TYPE_MAPPING) |

## Development & versioning

| Document | Owns |
| -------- | ---- |
| [development/docker-test-stack.md](development/docker-test-stack.md) | Docker compose / multi-engine test stack |
| [development/RUST_REVIEW_INVENTORY.md](development/RUST_REVIEW_INVENTORY.md) | Rust module inventory, review evidence, status and defensible review percentages |
| [development/msdtc-recovery.md](development/msdtc-recovery.md) | MSDTC recovery runbook |
| [Versioning](version/VERSIONING_STRATEGY.md) | [Quick reference](version/VERSIONING_QUICK_REFERENCE.md), [release automation](version/RELEASE_AUTOMATION.md), [changelog template](version/CHANGELOG_TEMPLATE.md) |

## Also see

- Native engine docs: [`native/doc/README.md`](../native/doc/README.md)
- Release history: [`CHANGELOG.md`](../CHANGELOG.md)

# Release report

**No release has been made.** The crate is 0.1.0-dev at the foundation stage (M0–M3 complete; see
ROADMAP.md). `check_all --release` fails while any milestone of the first release is pending, by design.

## Gate state (2026-12-25)

| Gate | State |
|---|---|
| Builds (validation and release; static, static-pic and relocatable), tests, smoke, example | passing (`check_all`) |
| Tooling self-test, support truth, documentation, dependency review | passing |
| SPARK proof scope | passing (SPARK.md) |
| Fuzz smoke | passing (0 failures) |
| Line coverage | 92.99 %; `check_coverage` requires the release target of 90 % (TESTING.md) |
| Platforms | Linux verified locally; Windows and macOS through CI (`.github/workflows/ci.yml`) |
| Milestones M4–M19 | pending |

## Open release obligations

- Replace the path pins of imagelib, jpeglib, giflib, zlib and textrender by released versions or pinned
  revisions (DEPENDENCIES.md).
- Distribution and patent review of each compressed codec before it is advertised (NOTICE.md).
- Standards access and conformance corpora recorded as blockers in ROADMAP.md.

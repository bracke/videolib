# Agent instructions — videolib

Native Ada 2022 video library. Reading never writes; only `Videolib.Outputs`, `.Writers`, `.Copying` and `.Converting` make files. The normative specification is `docs/IMPLEMENTATION_PLAN.md`
(§ numbers below refer to it); `docs/SPECIFICATION.md` records the decisions taken while implementing it,
and `docs/FORMAT_SUPPORT.md` what is verified today.

## Rules (§1.1, permanent)

- Ada 2022 only, for the library, tools, test generators and fixtures written as code. No C/C++/Rust/Python/
  shell programs or scripts are committed. Alire, GNAT tools, GPR and CI YAML files are allowed; CI steps
  are single commands that run the Ada tools.
- No third-party codec source, translations of existing implementations, bindings, platform decoders,
  plugins or subprocesses. Codec behaviour comes from the normative specifications in `docs/STANDARDS.md`.
  One exception (owner decision 2026-12-28): the system's Vulkan library, loaded at run time, for decoding and encoding
  on the graphics card (M33, M38), behind a build option.
- Correctness and security before speed. Never remove assertion, range, validity or overflow checks.
- Public specs carry GNATdoc comments in the leading style (`@summary`, `@description`, `@param`, `@return`,
  `@field`, `@enum`); zero GNATdoc and compiler warnings. Lines at most 120 characters.
- Every failure is a `Videolib.Status_Code` plus bounded diagnostics. Programming errors may raise; they are
  never converted into apparent success.
- Nothing is advertised in `Videolib.Capabilities`, `docs/FORMAT_SUPPORT.md` or the README without passing
  tests; `check_support` keeps the documentation equal to the capability table.
- Upstream changes to imagelib, jpeglib, giflib, zlib or project_tools are made in those projects with the
  owner's authorisation, never by copying code here.

## Layout

| Path | Content |
|---|---|
| `src/` | library: public packages `Videolib.*`, private implementation `Videolib.Internal.*`; `src/patented/` (formats that patents may cover) or, by default (`MEDIA_PATENTED_FORMATS=disabled`), `src/patented_off/`, which refuses them; `src/vulkan/` or, with `VIDEOLIB_VULKAN=disabled`, `src/vulkan_off/`; `src/network/`: `Videolib.Network.*`, the only code that opens connections |
| `tests/` | crate `videolib_tests`: AUnit suite; test packages are `Videolib.Testing.*`. Built with every format into `bin/`, and with `-XMEDIA_PATENTED_FORMATS=disabled` into `bin/plain/` |
| `tests/src/shared/` | fixture generators (`Videolib_Fixtures`), shared with the tools |
| `tests/fixtures/` | `MANIFEST.md`: size, digest and licence of every generated fixture |
| `tools/` | crate `videolib_tools`: `check_all`, `fetch_vectors`, `generate_fixtures`, `check_fixtures`, `check_support`, `fuzz_video`, `benchmark_video`, `check_coverage` |
| `public_api_smoke/` | external consumer using only public packages |
| `examples/` | headless examples (`inspect_video`, `play_video`, `render_frame`, `play_stream`, `copy_video`, `encode_video`, `convert_video`) |
| `docs/` | specification companions; `public_docs.gpr` drives GNATdoc |

## Commands (alr 2.1.0, gnat_native 15.2.1)

```sh
alr build
alr test                                        # builds tests/ and runs the suite; nonzero on failure
alr --chdir=tests exec -- ./bin/videolib_tests M3-02   # only routines whose name contains M3-02
alr --chdir=public_api_smoke build && public_api_smoke/bin/public_api_smoke
alr --chdir=examples build && examples/bin/inspect_video --self-test
alr --chdir=tools build
alr --chdir=tools exec -- ./bin/check_all       # the gate; --release also fails on PENDING lanes
alr --chdir=tools exec -- ./bin/generate_fixtures   # after changing a generator; update MANIFEST.md
alr --chdir=tools exec -- ./bin/check_support --write  # after changing Videolib.Capabilities
```

GNATprove: never `-j0` on the development machine. Run it, and `check_all` (which runs it with `-j4`), in a
memory-capped scope:

```sh
systemd-run --user --scope -q -p MemoryMax=18G -p MemorySwapMax=0 alr --chdir=tools exec -- ./bin/check_all
```

## Milestone acceptance

Work milestone by milestone (§9). A milestone is complete only when each of its acceptance IDs (M<n>-<k>)
is named by a passing test or `check_all` lane (`check_all` verifies the names), `docs/FORMAT_SUPPORT.md`
and `docs/ROADMAP.md` state the status truthfully, and `check_all` passes. Add the milestone to `Completed`
in `tools/src/check_all.adb` and remove it from the pending list. Record blockers in `docs/ROADMAP.md`
instead of approximating.

## Ada automation

Use Ada 2022 for automation, including builds, tests, fixture generators,
benchmarks, release checks and CI helpers. Do not create, generate, restore
or run scripts. This includes temporary wrappers and inline interpreter
commands. Use the existing compiled tools and pass arguments directly.
If a tool is missing, implement it in Ada and document how to build and
test it. Keep test inputs as data and use compiled helpers for executable
fixtures.

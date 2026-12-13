# PS2Recomp upstream patch set

This file records the inbound pinned patch stack. Potential outbound pull
requests from the local work are tracked separately in
[upstream.md](upstream.md).

## Pinned base

The framework checkout starts from:

```text
ran-j/PS2Recomp main
e5636981a1c9de368f6b71e819c3dc188dfedbf4
```

The local branch is `game/disney-princess-enchanted-journey`. The patch
stack now lives as branches of the fork in `.gitmodules`.
`scripts\bootstrap-framework.ps1` checks out the revision the root
repository pins, and `-Ref <branch>` checks out a candidate. It no longer
replays pull requests onto this base, and this section is a historical
record.

All selected pull requests were open at the time of this analysis. Pinning is
intentional: future upstream rebases or merges should be evaluated rather than
silently changing generated code.

## Applied pull requests

| PR | Original commit(s) | Why this game needs it |
|---|---|---|
| [#352](https://github.com/ran-j/PS2Recomp/pull/352) | `5be9ada` | Chunks the generated function-table initializer. The retail-scale table otherwise produces an impractical compiler workload. |
| [#385](https://github.com/ran-j/PS2Recomp/pull/385) | `04a3508` | Enables SSE4.1 for GCC/Clang x86-64, required by runtime intrinsics under MinGW. |
| [#368](https://github.com/ran-j/PS2Recomp/pull/368) | `ccbf6a0` | Rejects delay slots incorrectly named by data-pointer tables as function starts. |
| [#371](https://github.com/ran-j/PS2Recomp/pull/371) | `1883a2d` | Rejects heuristic function starts that land in any known delay slot. |
| [#399](https://github.com/ran-j/PS2Recomp/pull/399) | `55005e9`, `a27e647`, `92a8ad4` | Adds data-referenced, instruction-formed, and table-referenced callable targets. It found 1,651 targets absent from the baseline analysis. |
| [#400](https://github.com/ran-j/PS2Recomp/pull/400) | `1acce17` | Makes EE `LQ`/`SQ` obey the hardware's forced 16-byte alignment. |
| [#415](https://github.com/ran-j/PS2Recomp/pull/415) | `649956f`, `9a73ddc` | Preserves the real delay-slot instruction when a terminal branch's slot lies at the next detected boundary. |
| [#443](https://github.com/ran-j/PS2Recomp/pull/443) | `b6d2d81` | Corrects the shift-amount mask for MMI `PSLLH`, `PSRLH`, and `PSRAH`. |

The resulting local cherry-pick hashes differ from the original hashes because
they have new parents. The bootstrap script tests patch equivalence with
`git cherry`, not local commit IDs.

## PR #359: investigated, not applied wholesale

[PR #359](https://github.com/ran-j/PS2Recomp/pull/359), “Fix boot hangs from
BIOS-only CD search and IOP module loading paths,” currently contains 91
commits. It mixes useful IOP/CD fixes with a broad integration stack, so
cherry-picking the pull request wholesale would make failures difficult to
attribute.

Three commits are direct candidates if boot logs demonstrate the matching
failure:

| Commit | Behavior |
|---|---|
| `c235b8a769141b07456373e0d6330b750cb04dcb` | Bind `sceCdLayerSearchFile` to host CD search |
| `89bda683049c7fd01dded9e3ad97041ca98ce731` | Load `sceSifLoadModuleBuffer` images from IOP RAM before EE RAM |
| `c511e4846db06e8b308c99b4732671fc99dbdfe3` | Add `sceSifSearchModuleByAddress` using the IOP module table |

The decision rule is evidence-based: capture a boot trace, identify the first
failed API/path, add the smallest relevant commit, rebuild, and repeat. Do not
preemptively import all 91 commits.

## Analyzer configuration

`scripts\recompile.ps1`:

1. Builds `ps2_analyzer` and `ps2_recomp` from the pinned checkout.
2. Runs the analyzer against the privately extracted `SLUS_216.60`.
3. Rewrites only output-generation settings:
   - multi-file output,
   - normal memory mode,
   - caller-selected worker count.
4. Writes generated sources beneath ignored `.work\generated\game`.

The top-level CMake project injects those sources into `ps2EntryRunner`,
removes the framework's placeholder registration file, and retains the
framework's unity-build batching. No generated game code is copied into the
upstream checkout. Runner-wide IPO is disabled by default at this scale:
MinGW's first complete link generated and serially compiled 512 LTO
partitions. It remains an opt-in release experiment.

A game override is used only where this exact retail build demonstrates a
build-specific requirement. The current override preserves libcdvd
command-state behavior: the host data copy is synchronous, but guest-visible
`sceCdRead`, `sceCdSync`, and `sceCdDiskReady` results model one pending
command. It is matched by filename, entry point, and CRC32 and does not alter
PS2Recomp's global CD stubs.

## Local runtime correctness and profiling work

The title path exposed several framework-level defects that are covered by
focused regressions:

- `SQRT.S` now reads the encoded `ft` operand rather than `fs`.
- PS2 exponent-255 float values compare as finite values instead of host IEEE
  infinities/NaNs, and translated MIN/MAX operations use the same ordering.
- Keyboard and physical-controller active-low button masks are merged instead
  of selecting only one input source.
- The texture-page mirror is a 64-entry direct-mapped cache with invalidation
  and multi-page visibility coverage.

- VU (`PS2X_TRACE_VU_STORE_QWORD`, `PS2X_TRACE_VU_VF`, `PS2X_TRACE_VU_VI`)
  and VIF1 (`PS2X_TRACE_VIF1_QWORD`) trace variables are read once per
  process. They must now be set before launch.
- VIF1 PATH2 now rejoins incomplete PACKED, REGLIST, IMAGE, and FLG=3 GIF
  packets across `DIRECT` commands and DMA boundaries. Pending data is cleared
  on memory and VIF1 reset, and focused split-packet regressions cover the
  byte-exact continuation path.

Both of the last two fixes are generic upstream candidates. See
[upstream.md](upstream.md) for proposed PR boundaries and validation gates.

`PS2X_PROFILE_GS=1` enables bounded five-second aggregate reports for CPU GS
submission, CLUT, transfer, upload, clear, and presentation work. It is
disabled by default and times whole backend calls rather than individual
pixels. An earlier conclusion from it, that GS cost was irrelevant, came from
a run without a disc image and is withdrawn; see
[PC port status](pc-port-status.md#correction-there-was-no-five-second-guest-stall).

## First-gameplay framework changes (2026-11-22)

Generic fixes:

- R5900/COP2: truncating `CVT.W.S`, saturating VFTOI, hardwired VF0, MAC and
  status from macro FMAC operations, CMSAR0 for `VCALLMSR`, VU0 data memory
  for COP2 load/store macros, VDIV/VSQRT/VRSQRT and VCLIP semantics.
- MPEG: callbacks survive `sceMpegInit`, DATA stream callbacks, no parking of
  pull-model players, end flag, no hard-coded foreign libmpeg globals.
- IOP: vblank handlers, SPU2 RAM/DMA/voice cursors, ADPCM/ADSR mixing,
  AutoDMA PCM delivery, idle fast path.
- EE scheduler: constant-time cycle accounting and pacing rebase.
- VIF: V4-5 widening, VIF0 compressed UNPACK.
- VU1: predecoded interpreter with identical results.
- Vulkan: eight frame contexts, submission at vblank and idle, non-blocking
  FINISH.

Opt-in: `PS2Memory::setAsyncVif1`, for games that kick one display-list chain
per frame. Only this game's override enables it.

The recompiler fixes require regenerating the game sources.

## Reproducibility warning

The first-gameplay fixes were recorded in framework commit `278d058`; audio,
input, progressive presentation, VU1 and dispatcher follow-ups in `0794e9b`.
Both are squashed into `a179ad3` on `game/dpej-rebase`. Since 2026-12-13 the
root repository pins the head of that branch: `b365677`, then `538e5d3`, which
adds VU1 capture and replay (`PS2X_VU1_CAPTURE`, `ps2x_vu1_replay`);
`scripts\bootstrap-framework.ps1` checks it out and verifies it. The
`SQRT.S`, MIN/MAX and COP2 fixes also require regenerating the game sources.

## Upstream review (2026-12-12)

`ran-j/PS2Recomp` `main` is 25 commits past the pinned base, at `a25c97a`.
The root repository pinned the framework at `8de81e3` (the old stack plus
the IOP heap/SIF fix) until 2026-12-13. A rebased candidate is on branch
`game/dpej-rebase` of the framework fork, at `b365677`. It passed the gates
below and the root repository now pins it. The local commits 278d058 and 0794e9b were squashed
into one commit (`a179ad3`) so their overlap with upstream was resolved once.
The pre-rebase branch is kept as `backup/pre-rebase-2026-12-12`.

**Inbound patch stack after the rebase**

| PR | Status on upstream `main` |
|---|---|
| #385, #443 | Merged upstream; dropped from the local stack by the rebase. |
| #415 | Upstream #359 decodes the real delay slot past `function.end` the same way; the local fix commit is dropped, and its regression tests are kept and run against upstream's implementation. |
| #352, #368, #371, #399, #400 | Still open; rebased cleanly and kept as local commits. |

**What upstream `main` brings.** #359 was merged as `ccc1655`. This
document previously declined to apply it wholesale; rebasing onto `main` now
includes all of it. Other merges: EE kernel thread-id returns (#458, #460),
restoring initial priority on dormant threads (#459), `DeleteThread` rules
(#463), timrman period anchoring (#447), `CVT.S.W` truncation (#457), VU1
EFU numbering (#312) and vf0 for the lower instruction (#454), VU memories
through the special-address path (#303), VIF MPG wrap (#437), long DMA chains
and DMAC-form TADR/ASR (#313), packet QWC at terminate (#378), Ghidra map
alignment (#456), and MSVC/clang-cl build fixes.

**Where the local framework work and #359 overlapped**, the candidate
takes upstream's version:

- **SPU2 and audio:** upstream's SPU2 emulator, `IopMemory::mixSpu2`, and
  `Spu2AudioOutput` (a lock-free ring with adaptive resampling) replace the
  local SPU2 model and the `audioFrames` / `PS2AudioBackend::submitFrames`
  route. This also supersedes most of audit finding F2. The local
  `PS2AudioBackend` still handles HLE sound commands.
- **libgraph GS stubs** (`sceGsResetGraph`, `sceGsSetDefDispEnv`,
  `sceGsSetDefDBuffDc`) and their tests come from upstream.
- **GS texture page cache:** upstream's copy-on-write live pages replace the
  local 64-entry direct-mapped cache. `PS2X_GS_STATS` replaces
  `PS2X_PROFILE_GS`.
- **Shared behaviour:** IOP printf formatting, RPC server priority (`-1` =
  registered outside a thread, mapped to `0x40` for the local
  guest-thread RPC path), `sceSifSetDmaIntr` completion, VCALLMSR/CMSAR0,
  and VBlank re-anchoring.

**Local work kept on top of upstream:** the IOP idle fast path
(`idleUntil`, now bounded by the SPU2 AutoDMA block boundary), IOP VBlank
handlers, GS early-depth rejection, VIF tag forwarding and the DMA chain-cap
warning, VU1 predecoded pairs with upper-destination shadowing, async VIF1,
float compare/convert helpers, and the IOP heap reuse and SIF fixes from audit
F1/F3. Upstream independently changed `IopMemory::allocate` to first fit over
sorted blocks, which is the core of audit F1. The local version adds
`ALLOC_LAST`, total-free reporting, and alignment and overflow guards.

**Fixes made during the rebase**

- VU1: an upper instruction that writes vf0 now takes the shadowed path, so
  the lower instruction still reads (0,0,0,1). Upstream's #454 test caught
  this gap in the predecoded interpreter.
- Upstream's async CPU raster backend is not installed over the parallel
  (Vulkan) GS backend.
- `ps2_log.h` is included directly where upstream code relied on
  `ps2_runtime.h` to include it.
- Upstream's `testCdvdReadClock` uses `localtime_r`, which MinGW lacks;
  the call is now guarded.
- The GS early-depth differential test reads VRAM through the backend,
  which now owns its local memory.

**Gates before moving the root pin to the candidate**

1. Full framework suites pass on Windows/MinGW. Done: `ps2x_tests` 573/573
   and all five IOP suites. The standalone `ps2EntryRunner` still fails to
   link because of the known MinGW `CloseWindow`/`ShowCursor` collision
   (audit F10). The root project is not affected.
2. Regenerate the game sources with `scripts\recompile.ps1`. The recompiler
   changed: delay-slot decode, #456, and VU0 `VCALLMSR`. Done 2026-12-12:
   9,899 function declarations (previously 9,849) and 180 library stubs
   (previously 135). The new stubs are SDK entry points (`sceDma*`, `sceMc*`,
   `scePad*`, `sceSif*` and others) that previously had no table entry at
   all. 116 old function starts are now mid-function entries of their
   containing functions and stay reachable through the table. The Release
   runner builds.
3. Retail validation: cold boot, movies, menus, new game, the first room, and
   the first doorway. Check audio specifically, because the SPU2 output path
   changed. Partly done 2026-12-12: cold boot, logo movie, menus, a warped
   New Game into Belle Chapter 1, a save loaded into the first room, the
   first doorway, the tutorial skip, and an autosave/reload all work. A
   capture shows the SPU2 mix keeps real time without dropouts. Done
   2026-12-13: one normal cold New Game from an empty memory card through
   the intro movie, name entry, creator, first doorway and tutorial skip to
   free roam at 30 fps. The pin was moved with one follow-up left open: a
   listening check for host audio hitches.
4. Update `scripts\bootstrap-framework.ps1`, which still replays the old
   pinned stack (audit F8). Done 2026-12-12: by default the script checks
   out and verifies the root repository's pin. `-Ref game/dpej-rebase`
   checks out the candidate.

## Remaining upstream risk

PS2Recomp documents two broad limitations:

- VU and GS performance is currently poor.
- Hardware emulation is partial and many paths remain stubbed.

This project therefore treats successful C++ generation as a compiler
milestone, not proof of a working port. Runtime boot, graphics, IOP RPC,
streaming, audio, movies, input, and save data each require separate evidence.

# Technical Audit: Disney Princess: Enchanted Journey PS2 Recompilation

- **Audit date:** 2026-12-12
- **Root repository revision:** `29ad84d` (`Advance gameplay routing and project status`)
- **Pinned `PS2Recomp` submodule revision:** `0794e9b` (`Improve gameplay runtime performance and stability`)
- **Target executable:** `SLUS_216.60` (USA), CRC32 `0x0AB87E75`, entry point `0x00100008`

## Executive Summary

The integration layer for *Disney Princess: Enchanted Journey* is well structured in its boundaries: copyrighted disc contents, manifests, and generated C++ remain isolated under `.work/`, ISO identity is strictly enforced via SHA-256 and `SYSTEM.CNF` serial checks, game-specific overrides are scoped by filename, entry point, and CRC32, and the underlying framework test suites are healthy.

**Headline P0 finding:** The current progression blocker on the first doorway (`Loading. Please wait...`) is **not** caused by SIF command handler `cid=0x0` being removed from the IOP handler table. Inspection of `PS2Recomp` and `.work/logs/gameplay-sif-trace/stderr.log` shows that `cid=0x0` (`0x6A0D4`) is registered once and never cleared or removed. Instead, **`IopMemory::allocate()` is a monotonic bump allocator** over an 832 KiB heap (`0x00120000`–`0x001F0000`) that never reclaims freed blocks. After 353+ EE-to-IOP SIF commands (each permanently advancing `m_heapCursor` by `0x20` bytes) plus `AllocSysMemory`/`FreeSysMemory` churn across movies, menus, and room loads, `m_heapCursor` reaches `HeapLimit` (`0x001F0000`). `IopRpcBridge::handleSifCommand()` then fails to allocate its 32-byte packet buffer and returns `false`, which `disneySifSendCmd()` misleadingly logs as `"SIF command had no registered IOP handler"`.

---

## Summary of Findings

| ID | Severity | Area | Summary | Primary Files |
|---|---|---|---|---|
| **F1** | **Critical (P0)** | IOP Memory / SIF | Monotonic IOP bump allocator exhausts 832 KiB heap and breaks `handleSifCommand` | [iop_memory.cpp](../PS2Recomp/ps2xIOP/src/emulator/core/iop_memory.cpp#L311-L369), [iop_rpc.cpp](../PS2Recomp/ps2xIOP/src/emulator/services/iop_rpc.cpp#L418-L450), [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L1103-L1113) |
| **F2** | **High** | Audio / Pacing | 341 ms double-buffered audio, 32 KiB stack/vector churn, unbounded `m_autoDma`, missing 1 ms Win32 timer | [ps2_audio.cpp](../PS2Recomp/ps2xRuntime/src/lib/ps2_audio.cpp#L82-L344), [EeScheduler.cpp](../PS2Recomp/ps2xRuntime/src/lib/Kernel/EeScheduler.cpp#L36-L1910), [iop_spu2.cpp](../PS2Recomp/ps2xIOP/src/emulator/core/iop_spu2.cpp#L605-L630) |
| **F3** | **High** | IOP SIF ABI | `sceSifSetCmdBuffer` and `sceSifSetSysCmdBuffer` return `0` instead of previous buffer pointer | [iop_rpc.cpp](../PS2Recomp/ps2xIOP/src/emulator/services/iop_rpc.cpp#L192-L201) |
| **F4** | **High** | Framework SIF | Upstream `ps2_stubs::sceSifSendCmd` reads O32 stack slots instead of EABI64 `$a4`/`$a5` and skips IOP dispatch | [SIF.cpp](../PS2Recomp/ps2xRuntime/src/lib/Kernel/Stubs/SIF.cpp#L25-L52), [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L1017-L1136) |
| **F5** | **High** | Overrides / Perf | Replaced functions omit `ctx->pc = GPR_U32(ctx, 31)`, uncached `std::getenv()` on hot paths, unchecked tracer reads | [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L122-L1302), [iop_rpc.cpp](../PS2Recomp/ps2xIOP/src/emulator/services/iop_rpc.cpp#L20-L24) |
| **F6** | **Medium** | VIF1 / VU1 / GS | `VIF_DIRECT` payload split across DMA transfers is dropped; synchronous `XGKICK` inherits `FE_TOWARDZERO` | [ps2_vif1_interpreter.cpp](../PS2Recomp/ps2xRuntime/src/lib/ps2_vif1_interpreter.cpp#L491-L553), [ps2_vu1_core.cpp](../PS2Recomp/ps2xRuntime/src/lib/vu/ps2_vu1_core.cpp#L2384-L2608) |
| **F7** | **Medium** | Paths / Saves | `configureSaveRoot()` lacks `error_code`/empty-parent guards; `disney_princess_io.cpp` treats UTF-8 path file as ANSI | [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L1316-L1343), [disney_princess_io.cpp](../src/disney_princess_io.cpp#L25-L42) |
| **F8** | **Medium** | Reproducibility | `bootstrap-framework.ps1` replays 11 old PRs onto `e563698` and omits pinned commits `3f45c62`, `278d058`, `0794e9b` | [bootstrap-framework.ps1](../scripts/bootstrap-framework.ps1#L28-L121), [.gitmodules](../.gitmodules) |
| **F9** | **Medium** | Build Hygiene | `recompile.ps1` leaves stale `.cpp` files under globbed `.work/generated/game` and builds tools inside `PS2Recomp/out` | [recompile.ps1](../scripts/recompile.ps1#L16-L87), [CMakeLists.txt](../CMakeLists.txt#L71-L74) |
| **F10** | **Medium** | MinGW Build | Standalone `PS2Recomp` `CloseWindow` collision and `ThreadNaming.h` `GetModuleHandleW` ODR warning | [CMakeLists.txt](../CMakeLists.txt#L37-L46), [ThreadNaming.h](../PS2Recomp/ps2xRuntime/include/ThreadNaming.h#L14-L24) |
| **F11** | **Low** | Docs / Hygiene | Stale open items in `TODO.md` / `pc-port-status.md`, outdated doorway root cause, untracked `imgui.ini` | [TODO.md](../TODO.md), [pc-port-status.md](../docs/pc-port-status.md), [.gitignore](../.gitignore) |
| **F12** | **Low** | Recomp Coverage | 3,020 unresolved indirect branches and 129 stubs under heuristic discovery | [executable.md](executable.md#L83-L122) |

---

## Detailed Findings & Suggested Fixes

### F1 (Critical / P0 — Gameplay Blocker): Monotonic IOP heap allocator exhausts 832 KiB heap and breaks SIF command delivery

**Locations**
- [iop_memory.h](../PS2Recomp/ps2xIOP/src/emulator/core/iop_memory.h#L27-L28) (`HeapBase = 0x00120000u`, `HeapLimit = 0x001F0000u`), [line 97](../PS2Recomp/ps2xIOP/src/emulator/core/iop_memory.h#L97) (`m_heapCursor`)
- [iop_memory.cpp](../PS2Recomp/ps2xIOP/src/emulator/core/iop_memory.cpp#L311-L369) (`IopMemory::allocate`, `freeAllocation`, `maxFreeMemory`)
- [iop_rpc.cpp](../PS2Recomp/ps2xIOP/src/emulator/services/iop_rpc.cpp#L418-L450) (`IopRpcBridge::handleSifCommand`)
- [iop_sysmem.cpp](../PS2Recomp/ps2xIOP/src/emulator/imports/iop_sysmem.cpp#L28-L45) (`AllocSysMemory`, `FreeSysMemory`, `QueryMaxFreeMemSize`, `QueryTotalFreeMemSize`)
- [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L1103-L1113) (`disneySifSendCmd`)

**Root Cause**
In `IopMemory::allocate()`, non-fixed allocations always start searching at `m_heapCursor` and set `m_heapCursor = std::max(m_heapCursor, candidate + size)` (lines 328–349). `IopMemory::freeAllocation()` erases the entry from `m_allocations` and clears `m_owned`, but never moves `m_heapCursor` backward or reuses freed gaps below `m_heapCursor`. Likewise, `maxFreeMemory()` simply returns `HeapLimit - m_heapCursor`.

Every EE-to-IOP SIF command in `IopRpcBridge::handleSifCommand()` calls `m_memory.allocate(packetSize, 16u)` and immediately calls `m_memory.freeAllocation(packetAddress)` after executing the IOP handler (lines 418–436). Because `m_heapCursor` never retreats, every `handleSifCommand` call—as well as every transient IOP `AllocSysMemory`/`FreeSysMemory` buffer during module loads, movie audio, and level streaming—permanently consumes address space until `m_heapCursor` reaches `0x001F0000`.

Evidence in `.work/logs/gameplay-sif-trace/stderr.log`:
1. `cid=0x0` (`function=0x6a0d4`, `gp=0x72814`, `table=0x6a970`) is registered once at line 120 and is **never** cleared or removed (`RemoveCmdHandler` / `ExitCmd` never fire).
2. `handleSifCommand` executes and frees 353 EE-to-IOP packets (lines 120–1354), advancing `m_heapCursor` even when `packetAddress` is immediately freed.
3. On the 354th and 355th commands (lines 1357–1358), `IopMemory::allocate(0x1C, 16u)` returns `0u`. `handleSifCommand` hits `if (packetAddress == 0u) return false;` at line 421 before its trace log, so no `[IOP SIF]` error is printed.
4. `disneySifSendCmd()` treats any `false` return from `handleIopSifCommand()` as `"SIF command had no registered IOP handler"`, masking the OOM condition.
5. `SCREAM Error: cause 15 -> 1560, 0, 0, 0` at `stderr.log:1240` also occurs late in the run and should be re-checked once IOP heap reuse is restored.

**Suggested Fixes**
1. **Replace bump allocation with gap reuse in `IopMemory::allocate()`:** Keep `m_allocations` sorted by `address`. For mode `0` (`ALLOC_FIRST`), scan gaps from `HeapBase` upward to find the lowest aligned `[candidate, candidate + size)` that does not overlap any existing block. Support `AllocSysMemory` mode `1` (`ALLOC_LAST`, top-down from `HeapLimit`) in `iop_sysmem.cpp:30-32` as well. Remove `m_heapCursor` (or use it only if strictly monotonically initialized, not as an allocation floor).
2. **Fix `QueryMaxFreeMemSize` and `QueryTotalFreeMemSize`:** Update `IopMemory::maxFreeMemory()` to compute the largest contiguous free gap across `[HeapBase, HeapLimit]`, and add `IopMemory::totalFreeMemory()` summing all free gaps for ordinal 8 in `iop_sysmem.cpp:43-44`.
3. **Separate SIF command failure causes:** Have `IopRpcBridge::handleSifCommand()` log distinct diagnostics (or return a status enum) for `NoHandler`, `AllocFailed`, `WriteFailed`, and `FreeFailed`, and update `disneySifSendCmd()`'s log message accordingly.
4. **Add a regression test:** Add an IOP test in `PS2Recomp/ps2xIOP/tests/iop_emulator_tests.cpp` performing > 832 KiB of cumulative `AllocSysMemory`/`FreeSysMemory` and `handleSifCommand` cycles to verify heap reuse without exhaustion.

---

### F2 (High — Audio & Frame Pacing): Recurring 1–2 s audio/gameplay hitches, 341 ms double-buffer latency, and missing Windows high-resolution timer

**Locations**
- [ps2_audio.cpp](../PS2Recomp/ps2xRuntime/src/lib/ps2_audio.cpp#L82-L83), [lines 240–344](../PS2Recomp/ps2xRuntime/src/lib/ps2_audio.cpp#L240-L344)
- [EeScheduler.cpp](../PS2Recomp/ps2xRuntime/src/lib/Kernel/EeScheduler.cpp#L36), [lines 1851–1855](../PS2Recomp/ps2xRuntime/src/lib/Kernel/EeScheduler.cpp#L1851-L1855), [lines 1898–1910](../PS2Recomp/ps2xRuntime/src/lib/Kernel/EeScheduler.cpp#L1898-L1910)
- [iop_spu2.cpp](../PS2Recomp/ps2xIOP/src/emulator/core/iop_spu2.cpp#L605-L630)

**Root Causes**
1. **Large double-buffer chunking & main-thread-coupled refill:** `StreamFrames = 8192` frames (170.7 ms per buffer, ~341 ms primed latency across 2 buffers) and `MaxQueuedFrames = 48000` (1.0 s). `UpdateAudioStream()` is only called synchronously inside `PS2AudioBackend::submitFrames()` when the EE advances the IOP clock, so any host/EE pause drops an entire 170 ms buffer into underrun while `DPRE_60_FPS=1` or fast-forward bursts overflow the 1-second queue and abruptly drop samples.
2. **Per-call stack and vector overhead:** `ps2_audio.cpp:274` zero-initializes `std::array<int16_t, 16384> block{}` (32 KiB) on every `submitFrames()` call and shifts `queuedAudio` via `std::vector::erase(begin, ...)` instead of using a ring buffer.
3. **Default Windows timer resolution (15.625 ms):** `EeScheduler.cpp:1853` waits for 16.667 ms VBlank deadlines using `std::condition_variable::wait_until`, but `timeBeginPeriod(1)` (or `CreateWaitableTimerExW` with `CREATE_WAITABLE_TIMER_HIGH_RESOLUTION`) is never enabled on Windows. Under a 15.625 ms OS tick, `wait_until` periodically overshoots to ~31 ms, stalling EE/IOP execution long enough to cause cyclic audio/frame hitches.
4. **Unbounded AutoDMA queue:** `IopSpu2::m_autoDma` (`std::deque<StereoFrame>`) grows without cap in `writeAutoDma()`.

**Suggested Fixes**
1. **Enable 1 ms Windows timer resolution:** Add an RAII timer-period guard (`timeBeginPeriod(1)` / `timeEndPeriod(1)` on `winmm`, or high-resolution waitable timer) scoped to `EeScheduler` / `PS2Runtime` execution.
2. **Shrink audio buffer & use a ring buffer:** Reduce `StreamFrames` to `1024`–`2048` frames (21–42 ms) and `MaxQueuedFrames` to ~`8192`–`9600` frames (170–200 ms). Replace `queuedAudio` + stack `block{}` with a fixed-capacity ring buffer (or `SetAudioStreamCallback` backed by a lock-free SPSC ring buffer so raylib's audio thread pulls smoothly without depending on EE/IOP dispatch cadence).
3. **Bound `m_autoDma`:** Cap `IopSpu2::m_autoDma[core]` (or drop stale frames beyond a safe threshold) to prevent runaway memory/latency if a guest pauses AutoDMA without disabling the register bit.

---

### F3 (High — IOP SIF ABI): `sceSifSetCmdBuffer` and `sceSifSetSysCmdBuffer` return `0` instead of the previous buffer pointer

**Location**
- [iop_rpc.cpp](../PS2Recomp/ps2xIOP/src/emulator/services/iop_rpc.cpp#L192-L201)

**Root Cause**
In Sony's IOP `sifcmd` library, `sceSifSetCmdBuffer(buf, len)` and `sceSifSetSysCmdBuffer(buf, len)` return the **previous** command buffer pointer so callers/IRX modules can chain or restore it. Currently both cases in `IopRpcBridge::dispatchSifCmdImport()` overwrite `m_userCommandBuffer` / `m_systemCommandBuffer` and return `setV0(0u)` (whereas the EE stub in [SIF.cpp](../PS2Recomp/ps2xRuntime/src/lib/Kernel/Stubs/SIF.cpp#L605-L607) correctly saves and returns `prev`).

**Suggested Fix**
Save `const uint32_t previous = m_userCommandBuffer;` (and likewise `m_systemCommandBuffer`) before updating, return `previous` via `setV0(previous)`, and add a focused unit test in `iop_emulator_tests.cpp`.

---

### F4 (High — Framework Architecture): Upstream `ps2_stubs::sceSifSendCmd` uses O32 stack offsets instead of EE EABI64 registers and skips IOP dispatch

**Locations**
- [SIF.cpp](../PS2Recomp/ps2xRuntime/src/lib/Kernel/Stubs/SIF.cpp#L25-L52) (`ps2_stubs::sceSifSendCmd`)
- [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L1017-L1136) (`disneySifSendCmd`)

**Root Cause**
On PS2 EE (EABI64), `sceSifSendCmd(cid, pkt, pktsize, src, dst, size)` passes all 6 arguments in registers `$a0`–`$a5` (GPR `4`–`9`). `PS2Recomp`'s generic `ps2_stubs::sceSifSendCmd()` erroneously reads `dstAddr` and `size` from O32 stack slots `sp+16` and `sp+20` (`SIF.cpp:28-29`), ignores `commandId`/`packetAddress`/`packetSize`, and never invokes `runtime->handleIopSifCommand(...)`. That forced this repository to maintain a 120-line reimplementation (`disneySifSendCmd`) in `src/disney_princess_overrides.cpp`.

**Suggested Fix**
Move the EABI64 argument reading (`GPR_U32(ctx, 4..9)`), packet header stamping, and `runtime->handleIopSifCommand()` dispatch into `PS2Recomp/ps2xRuntime/src/lib/Kernel/Stubs/SIF.cpp` (with a unit test) and remove `disneySifSendCmd` from `src/disney_princess_overrides.cpp`.

---

### F5 (High — Game Override Correctness & Performance): Replaced functions omit `ctx->pc = GPR_U32(ctx, 31)`, uncached `std::getenv()` on hot paths, and unchecked tracer reads

**Locations**
- [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L122-L162) (`*TraceEnabled()`), [lines 1017–1136](../src/disney_princess_overrides.cpp#L1017-L1136) (`disneySifSendCmd`), [lines 1160](../src/disney_princess_overrides.cpp#L1160), [1194–1202](../src/disney_princess_overrides.cpp#L1194-L1202), [1241–1302](../src/disney_princess_overrides.cpp#L1241-L1302) (`disneySceCd*`)
- [iop_rpc.cpp](../PS2Recomp/ps2xIOP/src/emulator/services/iop_rpc.cpp#L20-L24) (`sifCommandTraceEnabled()`)

**Root Causes**
1. **Missing return-PC update:** `disneySifSendCmd`, `disneySceCdRead`, `disneySceCdSync`, and `disneySceCdDiskReady` do not set `ctx->pc = GPR_U32(ctx, 31);` before returning, unlike `disneySetupHeap` (`line 106`), `disneyEndOfHeap` (`line 119`), and the generated stub wrappers (`sub_00311978_0x311978.cpp:12`). If reached via tail-jump (`j`) or direct dispatch rather than a generated `jal` wrapper that sets `ctx->pc` beforehand, `ctx->pc` remains pointing at the stub entry.
2. **Always-true return on failed SIF command:** `disneySifSendCmd()` sets `setReturnS32(ctx, 1)` at line 1135 even when `delivered == false`.
3. **Uncached `std::getenv()` on hot paths:** `cdTraceEnabled()` and `rpcTraceEnabled()` in `disney_princess_overrides.cpp`, and `sifCommandTraceEnabled()` in `iop_rpc.cpp:22`, call `std::getenv()` on every SIF command / CD call instead of caching in a function-local `static const bool`. (Notably, an earlier audit already had to cache `std::getenv()` in VU/VIF1 hooks after it accounted for 87.8% of game-thread samples.)
4. **Unchecked guest pointer reads in tracers:** `traceSceSifLoadModuleBuffer` (`line 1160`), `logHeapState` (`lines 1143–1149`), and `traceDisneyAllocator` (`lines 1194–1202`) call `READ32(...)` directly without checking `PS2_RAM_SIZE` bounds (unlike `timerRecordReadable()` at line 164).

**Suggested Fixes**
1. Add `ctx->pc = GPR_U32(ctx, 31);` to `disneySifSendCmd`, `disneySceCdRead`, `disneySceCdSync`, and `disneySceCdDiskReady`.
2. Return `0` (or verify retail caller expectations) when `handleIopSifCommand()` fails in `disneySifSendCmd()`.
3. Cache all `DPRE_TRACE_*` and `PS2X_TRACE_SIF_COMMANDS` environment lookups with `static const bool` initialized once per process.
4. Add address-bounds checks before `READ32(...)` in `traceSceSifLoadModuleBuffer`, `logHeapState`, and `traceDisneyAllocator`.

---

### F6 (Medium — Graphics / VIF1 / VU1): `VIF_DIRECT` payload split across DMA transfers is dropped; CPU GS inherits VU1 `FE_TOWARDZERO`

**Locations**
- [ps2_vif1_interpreter.cpp](../PS2Recomp/ps2xRuntime/src/lib/ps2_vif1_interpreter.cpp#L491-L553) (`processVIF1Data`)
- [ps2_memory.cpp](../PS2Recomp/ps2xRuntime/src/lib/ps2_memory.cpp#L360-L361) (`m_vif1PendingPath2*` state)
- [ps2_vu1_core.cpp](../PS2Recomp/ps2xRuntime/src/lib/vu/ps2_vu1_core.cpp#L2384-L2386), [line 1456](../PS2Recomp/ps2xRuntime/src/lib/vu/ps2_vu1_core.cpp#L1456), [lines 2607–2608](../PS2Recomp/ps2xRuntime/src/lib/vu/ps2_vu1_core.cpp#L2607-L2608)

**Root Causes**
1. **Split `VIF_DIRECT`/`VIF_DIRECTHL` DMA transfers:** In `processVIF1Data()`, if a `DIRECT` command's `qwCount` exceeds `availableQw` in the current DMA chunk (`truncated == true`), it processes `availableQw` and breaks out of the loop without recording the remaining `qwCount - availableQw` qwords. The next DMA chunk then attempts to decode raw GIF payload bytes as a VIFcode.
2. **Rounding mode leakage into CPU GS:** `VU1Interpreter::run()` sets `std::fesetround(FE_TOWARDZERO)` at line 2385 and only restores `previousRoundingMode` at function exit (line 2608). On synchronous runs (`DPRE_SYNC_VU1=1` or CPU GS), `XGKICK` / `finishXgkick()` invokes GIF/GS processing while `FE_TOWARDZERO` is still active.

**Suggested Fixes**
1. Track `m_vif1PendingDirectQwords` and `m_vif1PendingDirectHl` on `PS2Memory` (reset alongside `m_vif1PendingPath2Packet` in `ps2_memory.cpp:360-361` and VIF1 reset) so continuation chunks feed directly into the PATH2 reassembler before parsing new VIFcodes.
2. Wrap synchronous `finishXgkick()` / `processGIFPacket()` calls inside `VU1Interpreter` with an RAII guard that temporarily restores `previousRoundingMode` and re-applies `FE_TOWARDZERO` on return.

---

### F7 (Medium — Path & Save Robustness): Unhandled filesystem exceptions in `configureSaveRoot()` and ANSI-vs-UTF-8 path mismatch in `disney_princess_io.cpp`

**Locations**
- [disney_princess_overrides.cpp](../src/disney_princess_overrides.cpp#L1316-L1343) (`configureSaveRoot`)
- [disney_princess_io.cpp](../src/disney_princess_io.cpp#L25-L42) (`ConfigureDisneyPrincessIo`)
- [recompile.ps1](../scripts/recompile.ps1#L49-L54) (writes `.work/disc-image.path` as UTF-8)

**Root Causes**
1. `configureSaveRoot()` calls `fs::create_directories(root.parent_path())` without checking `!root.parent_path().empty()`. If `DPRE_MC_ROOT` is set to a single-component relative directory (e.g., `saves`), `root.parent_path()` is empty and `create_directories("")` throws `std::filesystem::filesystem_error` (or fails). None of the `fs::` calls in `configureSaveRoot()` pass `std::error_code`.
2. `scripts/recompile.ps1:50-54` writes `.work/disc-image.path` in UTF-8, while `disney_princess_io.cpp:41` constructs `std::filesystem::path(imagePath)` from `const char*`—which on Windows MSVC/MinGW interprets `char*` in the active ANSI codepage rather than UTF-8, breaking non-ASCII ISO paths on direct launches. Additionally, line 30 only strips trailing `\r` and `' '` (not `\t` or `\n`).

**Suggested Fixes**
1. In `configureSaveRoot()`, guard `!root.parent_path().empty()`, use `std::error_code` with explicit diagnostics, and pass `std::filesystem::u8path` / C++20 `std::u8string` where needed.
2. In `disney_princess_io.cpp`, trim all trailing ASCII whitespace and convert UTF-8 `recorded` bytes into `std::filesystem::path` via `reinterpret_cast<const char8_t*>(...)` (C++20) or `MultiByteToWideChar(CP_UTF8, ...)` on Windows.

---

### F8 (Medium — Reproducibility): `scripts/bootstrap-framework.ps1` does not reproduce pinned `PS2Recomp` commit `0794e9b`

**Locations**
- [bootstrap-framework.ps1](../scripts/bootstrap-framework.ps1#L28-L121)
- [.gitmodules](../.gitmodules#L1-L3)
- [README.md](../README.md#L43-L47)

**Root Cause**
The root repository pins the `PS2Recomp` submodule (`https://github.com/Tzeentchnet/DisneyPrincess-PS2Recomp.git`) at `0794e9b` (which contains local commits `3f45c62`, `278d058`, and `0794e9b` on top of the upstream base). However, `scripts/bootstrap-framework.ps1` ignores the submodule commit and instead checks out `ran-j/PS2Recomp` `e563698` and cherry-picks only the 11 older PR commits—producing a build missing all title, movie, audio, VU1, and scheduler fixes.

**Suggested Fix**
Update `scripts/bootstrap-framework.ps1` so the default path runs `git submodule update --init --recursive PS2Recomp` (verifying `HEAD == 0794e9b` or the superproject's recorded gitlink) and move the upstream PR-replay workflow behind an explicit `-FromUpstream` switch (plus a maintained patch stack or branch reference for `3f45c62..0794e9b`).

---

### F9 (Medium — Build Hygiene): `scripts/recompile.ps1` leaves stale generated `.cpp` files and builds host tools inside the submodule

**Locations**
- [recompile.ps1](../scripts/recompile.ps1#L16-L20), [lines 56–65](../scripts/recompile.ps1#L56-L65), [line 84](../scripts/recompile.ps1#L84)
- [CMakeLists.txt](../CMakeLists.txt#L71-L74)

**Root Cause**
`CMakeLists.txt` uses `file(GLOB _generated_sources CONFIGURE_DEPENDS "${DISNEY_PRINCESS_GENERATED_DIR}/*.cpp")`. Because `scripts/recompile.ps1` does not clean `.work/generated/game` before running `ps2_recomp.exe`, any function split, renamed, or removed between `PS2Recomp` revisions leaves orphaned `.cpp` files on disk that are silently compiled and linked into `DisneyPrincessRecomp.exe`. In addition, `$ToolBuild` points to `PS2Recomp/out/host-tools`, dirtying the submodule tree instead of using the top-level `build/` directory.

**Suggested Fixes**
1. Clear `.work/generated/game/*.cpp` and `*.h` before invoking `$Recompiler` in `scripts/recompile.ps1`.
2. Relocate `$ToolBuild` from `PS2Recomp/out/host-tools` to `build/host-tools` in `scripts/recompile.ps1`.

---

### F10 (Medium — MinGW Build): Standalone `PS2Recomp` `CloseWindow` link collision and `ThreadNaming.h` `GetModuleHandleW` ODR warning

**Locations**
- [CMakeLists.txt](../CMakeLists.txt#L37-L46)
- [ThreadNaming.h](../PS2Recomp/ps2xRuntime/include/ThreadNaming.h#L14-L24)

**Root Cause**
1. The root `CMakeLists.txt` strips `user32` from `ffmpeg`'s `INTERFACE_LINK_LIBRARIES` on MinGW to avoid a `CloseWindow` symbol collision with raylib, but `PS2Recomp/ps2xRuntime/CMakeLists.txt` does not carry this fix—so standalone `ps2EntryRunner` builds inside `PS2Recomp` still fail to link (`TODO.md:204-206`).
2. `ThreadNaming.h` hand-declares `GetModuleHandleW`, `GetProcAddress`, and `GetCurrentThread` with `__declspec(dllimport)` and custom typedefs (`HMODULE`), triggering MinGW ODR/redeclaration warnings wherever `<windows.h>` is also included.

**Suggested Fixes**
1. Move the MinGW `ffmpeg` `user32` workaround (or wrap raylib's Win32 header collision) directly into `PS2Recomp/ps2xRuntime/CMakeLists.txt`.
2. Move `ThreadNaming::SetCurrentThreadName` implementation out of `ThreadNaming.h` into a `.cpp` file that includes `<windows.h>` cleanly.

---

### F11 (Low — Documentation Drift & Repository Hygiene)

**Locations**
- [TODO.md](../TODO.md#L9-L16), [lines 263–267](../TODO.md#L263-L267)
- [pc-port-status.md](../docs/pc-port-status.md#L42-L60), [line 410](../docs/pc-port-status.md#L410)
- [.gitignore](../.gitignore) and root [imgui.ini](../imgui.ini)

**Observations**
1. `TODO.md:263-267` still lists `"REGLIST tags split across DIRECT"` and `"compressed VIF0 UNPACK formats (silently skipped)"` as open P1 tasks, even though [docs/ps2recomp-upstream.md](../docs/ps2recomp-upstream.md#L104) and [line 131](../docs/ps2recomp-upstream.md#L131) note both were already implemented in `278d058`.
2. `docs/pc-port-status.md:410` still states `"current fixes are uncommitted"` despite commits `278d058`, `0794e9b`, and `29ad84d`.
3. Both `TODO.md:9-16` and `docs/pc-port-status.md:42-60` diagnose the doorway freeze as `"command ID 0 disappeared from the IOP handler table"` rather than IOP heap exhaustion (F1).
4. `imgui.ini` is tracked/present in the repository root and not listed in `.gitignore`.

**Suggested Fixes**
Update `TODO.md` and `docs/pc-port-status.md` to reflect F1 and the already-landed VIF fixes, remove `imgui.ini` from tracking (if unintentional), and add `imgui.ini` to `.gitignore`.

---

### F12 (Low — Static Recompilation Coverage Risk)

**Locations**
- [executable.md](executable.md#L83-L122)

**Observations**
The heuristic ELF analyzer reports 9,819 discovered functions, 129 stubs, and **3,020 unresolved indirect-control-flow warnings**, and `executable.md:115-117` already documents merged routine boundaries (`0x001CD028` / `0x001CD040`). While not the current doorway blocker, indirect calls into unsplit or missing routines remain a high risk for later worlds, menus, and saving.

**Suggested Fixes**
1. Add an opt-in stub-invocation counter (`PS2X_TRACE_STUBS=1` or exit summary) in `PS2Recomp` to identify which of the 129 stubs are actually executed along gameplay routes.
2. Produce and check in (as non-copyrighted address metadata, or under `.work` if derived) a reviewed Ghidra function-boundary TOML/CSV map for `SLUS_216.60` once the first-doorway gate (F1) passes.

---

## Recommended Implementation Order

1. **Phase 1 — Unblock Doorway Progression:**
   - **F1:** Implement free-gap reuse + `maxFreeMemory`/`totalFreeMemory` in `IopMemory`, add `ALLOC_LAST` mode support in `iop_sysmem.cpp`, differentiate failure logging in `IopRpcBridge::handleSifCommand()`, and add an IOP heap-churn unit test.
   - **F3:** Return the previous buffer pointer in `sceSifSetCmdBuffer` / `sceSifSetSysCmdBuffer`.
   - Re-test the automated route through the first doorway and inspect whether `SCREAM Error: cause 15` disappears once the IOP heap stops exhausting.

2. **Phase 2 — Smooth Audio & Frame Pacing:**
   - **F2:** Enable 1 ms Windows timer resolution in `EeScheduler`/`PS2Runtime`, reduce `StreamFrames` (`1024`–`2048`), replace `ps2_audio.cpp`'s vector+stack block with a bounded ring buffer, and cap `IopSpu2::m_autoDma`.
   - **F5:** Add `ctx->pc = GPR_U32(ctx, 31)` to all replaced functions, cache `std::getenv()` lookups, and bounds-check diagnostic tracer reads.

3. **Phase 3 — Correctness, Reproducibility & Hygiene:**
   - **F4:** Upstream EABI64 `sceSifSendCmd` + IOP dispatch into `PS2Recomp`'s `SIF.cpp` and remove `disneySifSendCmd`.
   - **F6:** Preserve split `VIF_DIRECT` qwords across DMA transfers and restore rounding mode around synchronous `XGKICK` GIF calls.
   - **F7–F10:** Harden UTF-8 / `configureSaveRoot()` path handling, fix `bootstrap-framework.ps1` submodule pinning, clean `.work/generated/game` on recompile, and upstream MinGW `user32` / `ThreadNaming.h` fixes.
   - **F11–F12:** Sync `TODO.md` / `docs/pc-port-status.md`, ignore `imgui.ini`, add stub-hit telemetry, and build the reviewed Ghidra function map.

---

## Phase 1 Implementation Status (2026-12-12)

- **F1 — implemented and confirmed (2026-12-12).** On the rebase candidate, a loaded save walked through the first doorway into the great hall. All 204 SIF stream commands were delivered with their packets freed, and handler `cid=0` stayed registered. The text below is the original implementation note.
- **F1 detail.** `IopMemory` now keeps blocks sorted and reuses freed gaps (first fit; `allocateLast` for sysmem `ALLOC_LAST`), and `QueryMaxFreeMemSize` / `QueryTotalFreeMemSize` report the largest / total free gap. Note that 353 SIF packets account for only ~11 KiB of the 832 KiB heap, so if the heap was exhausted, other allocations (thread stacks, `AllocSysMemory`) used most of it. The next run's log decides:
  - `[IOP SIF] command from EE not delivered reason=...` gives the reason (`invalid-packet`, `no-handler`, `packet-alloc-failed`, `packet-write-failed`) with free-heap figures;
  - `[IOP SIF] sceSifExitCmd cleared ...` / `[IOP SIF] reset cleared ...` report the previously silent handler-table clears;
  - `[IOP sysmem] AllocSysMemory failed` and `[IOP thread] CreateThread stack allocation failed` report heap exhaustion at its source.
  A failed packet free after the handler ran is now reported (`packet-free-failed`) but counts as delivered.
- **F3 — implemented.** `sceSifSetCmdBuffer` / `sceSifSetSysCmdBuffer` return the previous buffer.
- **F5.1 — implemented.** `disneySifSendCmd`, `disneySceCdRead`, `disneySceCdSync` and `disneySceCdDiskReady` set `ctx->pc = $ra` on entry. `disneySifSendCmd` no longer calls every failure "no registered IOP handler".
- **Tests:** `ps2_iop_import_tests` gains heap-reuse, sysmem-mode and SIF-churn/buffer-swap tests. All four IOP suites pass.

## Status update (2026-12-12)

- **F1 — confirmed in gameplay.** See the first bullet above.
- **F9 — item 1 implemented.** `scripts/recompile.ps1` empties
  `.work/generated/game` before running the recompiler. The host tools are
  still built in `PS2Recomp/out/host-tools`, which the submodule ignores.
- **F8 — fixed.** `scripts/bootstrap-framework.ps1` checks out and verifies
  the submodule revision the root repository records.
  `-Ref <fork branch or commit>` checks out a candidate instead, with a
  warning. The script refuses to run over uncommitted changes or to strand
  commits that are on no branch. The upstream PR replay was removed: the
  fork's branches now hold the stack, recorded in
  `docs/ps2recomp-upstream.md`.
- **F11 — doorway diagnosis corrected** in `TODO.md` and
  `docs/pc-port-status.md`.

## Status update (2026-12-13)

- **Pin moved.** The root repository now pins framework `b365677`
  (`game/dpej-rebase`, upstream `a25c97a`), replacing `8de81e3`. The revision
  named at the top of this audit (`0794e9b`) is historical. A normal cold
  New Game from an empty memory card reached free roam in the great hall at
  30 fps on this revision before the pin moved.

# PC port status

## Current state

| Stage | Status | Evidence |
|---|---|---|
| Exact ISO validation | Complete | SHA-256 and serial enforced |
| ISO9660 manifest | Complete | 1,108 files with hashes/LBAs/signatures |
| Private full extraction | Complete | 926,743,837 payload bytes |
| Framework patch selection | Complete | Root pins `8637efc` (`game/dpej-rebase`) on upstream `a25c97a`; retail-validated at `b365677`, VU1 translation since then validated by replay |
| Host analyzer/recompiler build | Complete | MinGW/Ninja Release build |
| ELF analysis | Complete, heuristic | 9,819 discovered functions |
| C++ generation | Complete | Regenerated on the pinned framework: 9,899 declarations, 180 library stubs |
| Native runner compilation | Complete | Static MinGW runtime; FFmpeg DLLs alongside |
| Process launch | Working | `run-pc.ps1` and direct launch; 9 IRX modules in 0.7 s |
| Title and menus | Working | 30 fps |
| Movies | Working with audio output | Logo and intro play; SPU2 telemetry is non-silent |
| New-game flow | Working | Cold route from an empty card verified 2026-12-13: intro, name entry, character creator, cutscenes |
| Gameplay | **Past the first doorway** | The doorway loads the great hall; the tutorial skip leads to free roam; Belle Chapter 1 plays |
| Performance | **30 fps in light scenes; VU1-bound in heavy ones** | Jasmine Ch. 1 held 30 fps for 10 min; Cinderella, Little Mermaid and Snow White Ch. 1 dropped to 17-26 fps in places, limited by the VU1 interpreter thread; `DPRE_60_FPS=1` is experimental |
| Audio output | **Implemented; hitches follow guest slowdown** | ADPCM/ADSR/AutoDMA mix to a bounded 48 kHz host stream; no underruns at full speed, underruns only where the guest runs slow |
| Saving and loading | **Create, autosave and reload verified once** | On an empty card the "create a new save?" prompt creates the save; an autosave written after the tutorial skip reloads into the great hall |
| Physical keyboard/controller | Not verified | Validation used `PS2X_INPUT_FILE` |
| Beyond the opening room | Working on the tested route | Great hall (hub) and Belle Chapter 1 at 30 fps |

"Complete" means the stated artifact was produced and structurally validated.
It does not mean that the game is fully playable.

## Checkpoint: 2026-12-13, VU1 capture for ahead-of-time translation

The framework can now record the VU1 microprograms the game runs, and replay
them through the interpreter. This is the input and the oracle for
translating them ahead of time.

- **Capture.** `PS2X_VU1_CAPTURE=<file>` records, for a sample of the runs of
  each program, the micro memory and every input of the run, then what the
  run produced in the game. `<file>.tsv` lists every program with its run
  counts. Captures hold disc code and stay local (`.work\vu1-capture`).
- **Replay.** `ps2x_vu1_replay` (framework test build) replays a capture,
  checks every run against its in-game result, and with `--save` / `--check`
  compares digests (registers, cycles, data memory and XGKICK output)
  between builds. `--bench N` times it and `--list` lists the programs.

A four-minute Cinderella Chapter 1 capture (cutscenes and the street) holds
11,213 sampled runs. **All 11,213 replay exactly as they ran in the game:**
registers, PC, D/T stop, cycles taken and data memory. On this host the
interpreter takes 18.4 us per run, 14.0 ns per VU cycle.

What the capture shows about the game's microcode:

- **Programs are overlays.** The game swaps microprograms of 10-500 pairs into
  micro memory many times a frame, so the same program sits in thousands of
  different 16 KiB images. A first capture keyed by whole images reached
  74,704 keys and 5 GB in five minutes. A program is therefore identified by
  its entry and the code reachable from it (fallthrough, branch targets and
  delay slots, up to an E bit).
- **Programs are relocated.** The 1,641 programs collapse to **35** once made
  relative to their entry: the same code loaded at up to 313 addresses. VU
  branches are PC-relative, so each can be translated once and run at any
  base. The top 3 cover 68% of runs, the top 10 94%, all 35 100% of this
  route.
- **The code is on the disc.** All 35 are in the executable's data (file
  offsets 0x284000-0x29D000), so the set can be built from the disc, as
  SDF_Macross does, with play captures as a cross-check.
- **Most runs are MSCNT.** The game chains programs by ending one with the E
  bit and continuing with MSCNT. After such an end nothing is in flight
  (`VU1Interpreter::canRestartAtPc`), so the run is the same as an MSCAL at
  that PC. Only 4 of about 10.6 million runs resumed a program stopped by its
  cycle budget.

Plan for the translator:

1. Extract the microprograms from the executable, cross-checked against the
   captures.
2. Generate C++ per program, with the base address as a parameter. Each pair
   does exactly what the interpreter does, with its decode, hazard masks and
   latencies folded to constants. This is exact by construction, and shows
   how much of the 1.6x the per-pair bookkeeping costs.
3. At MSCAL/MSCNT, use a translated program only where micro memory holds its
   code pair for pair at that base, checked once per code generation.
   Anything else, a JR to an unknown target, or a budget stop falls back to
   the interpreter.
4. Then remove bookkeeping that static analysis proves dead: stalls that
   cannot happen inside straight-line code, and flags no later instruction
   reads.

Every step must reproduce the saved replay digests exactly.

**Step 2 done** (framework `acdec60`). `ps2x_vu1_aotgen --out-dir <dir>
<capture>` writes one function per microprogram, and configuring with
`PS2X_VU1_AOT_DIR=<dir>` compiles them in; `PS2X_VU1_AOT=0` turns them off at
run time. The generated code calls the interpreter's own `stepPair` with
each pair's decode as a constant, so the two cannot drift apart. Step 3's
selection (by entry pair, checked pair for pair once per code generation) is
in the same change. Steps 1 and 4 are open: programs still come from captures,
not the executable.

On the Cinderella capture all 11,213 runs start in one of the 35 translated
programs, none leaves it for the interpreter, and **all 11,213 digests
match**. Replay takes 11.30 ns per VU cycle, against 13.34 ns with
`PS2X_VU1_AOT=0` (5 repeats each): **1.18x**. Folding the decode is therefore
worth about a fifth; the rest of the 1.6x has to come from step 4.

**Step 4, first cut** (framework `d4cd022`). The generator follows each
program's reachable paths, including branch delay slots and the slot after
an E bit, and leaves out, per pair, the interpreter's wait for operands
(when nothing within the last three issues writes what the pair reads and
it waits on no pipeline) and the old VI value kept for a branch in the next
pair (when no next pair is such a branch). It cuts the wait in 3,026 of the
5,796 pairs and the VI backup in 5,528; all 35 programs are analyzed.
Validated 2026-12-13: **all 11,213 digests still match**, with every run
translated. Against a build of the same generated code with both cuts
forced off (step 2's code), 11 alternating runs per binary, pinned to one
core: **10.84 against 11.53 ns per VU cycle, 1.064x**; the two ranges do not
overlap. In that session the interpreter (`PS2X_VU1_AOT=0`) took 14.83 ns,
so translation now runs at about 1.37x.

**Step 4, flags** (framework `8637efc`). Flag work was the largest cost
left: a throwaway build without any FMAC flag update (wrong, 2,702 runs
differ) was 1.22x faster. Flags cannot simply be dropped when no
instruction reads them: sticky status bits accumulate, flags are state at
the end of a run (the next program can read them), and a budget stop can
come before any pair. So the cut is narrower. An FMAC's MAC and status
update is left out when on every path another FMAC queues them again, and
from it until that update has landed (three pairs later) nothing can look:
no flag instruction (FCEQ..FCGET, FSSET and FCSET included), no exit from
the program. Its sticky bits go to an accumulator the next update takes,
so status comes out the same. Budget stops are kept out of these stretches
by a check at the program entry and at every backward-branch target: if
the budget may not cover the cycles to the next check (counting the
longest waits: interlock 3, FDIV 13, EFU 54, XGKICK about 8.4k), the
program exits to the interpreter there, where the flags are exact. A
malformed XGKICK packet, which raises a fatal error mid-transfer, is the
one stop that can still show elided flags.

On the Cinderella capture 1,212 of the 2,292 FMAC pairs drop their update,
with 36 budget checks. **All 11,213 digests match** and no run exits to
the interpreter. Against the previous build, 11 alternating pinned runs:
**9.62 against 11.04 ns per VU cycle, 1.148x**; the interpreter in the
same binary took 13.96 ns, so translation runs at about **1.45x**. The
interpreter itself is unchanged within noise (13.96 against 13.83 ns).
`ps2x_tests` passes 576/576.

Generated programs compile as very large functions. One `cc1plus` can take
several GB, so the generator splits each program's pairs 48 to a file, and
builds that compile them should run under `scripts\watched-build.ps1` with
`-j 4` at most.

## Checkpoint: 2026-12-13, ten-minute soaks in four chapters

Each chapter was started with `DPRE_START_WORLD` and `PS2X_PERF_LOG=1`. Then
`scripts\soak.ps1` ran ten minutes of scripted play: moving in six
directions, turning the camera, using Cross and Square, and pausing every two
minutes. Figures cover the soak only, not boot or loading. Full speed is 60
vblanks/s, which is 30 guest frames/s.

| Chapter 1 | Stable 10 min | Vblanks/s avg | Min | Underruns | Latency drops (frames) |
|---|---|---|---|---|---|
| Cinderella | Yes | 56.6 | 34.0 | 607 | 0 |
| Jasmine | Yes | 59.8 | 58.7 | 0 | 0 |
| Little Mermaid | Yes | 51.8 | 38.8 | 1,419 | 0 |
| Snow White | Yes | 57.7 | 51.9 | 201 | 28,326 |

No run crashed, deadlocked or latched a black frame. Every underrun fell in
a five-second window where the guest ran below full speed. Below full speed
the IOP produces SPU2 samples more slowly (about 28 kHz at 35 vblanks/s), so
the host stream starves. **The audible hitches are guest slowdown, not a
defect of the SPU2 or host-audio path.** In Cinderella the slowdown lasted
about two minutes, near the start of the street with its enemies and light
cones; the rest of the soak held 60. Little Mermaid swung between about 39
and 60 with the soak's direction and camera; Snow White dipped to 52-57 in a
regular cycle.

**The bottleneck is the VU1 thread.** In the Cinderella slow window one
thread was 97% busy while the others stayed below 20%. External
instruction-pointer sampling (2,000 samples per thread, symbolized with `nm`)
put 77% of that thread in `VU1Interpreter::run`, plus about 6% in
`processVIF1Data`, `execLower` and XGKICK. The EE game thread spent 84% of its
samples blocked in a system wait. The GS runs on the GPU (paraLLEl-GS on an
RTX 5070), so GPU fill rate is not the limit. The hot code in `run` is the
per-pair bookkeeping: fetching the predecoded pair, interlock ready-cycle
checks and pipeline writes. That interpreter was already rewritten for about
2.2x, so trimming it further is unlikely to deliver the 1.6x these scenes
need.

## Checkpoint: 2026-12-13, cold New Game on the candidate; pin moved

One normal cold New Game ran on the candidate build (`b365677`), with an
empty memory card and no `DPRE_START_WORLD`, saves or state-forcing
diagnostics. Input came from `scripts\drive.ps1`.

- **Boot.** On an empty card the game asks "No Disney Princess save data
  present ... Do you wish to create a new save?". The logo movie, title and
  menus followed.
- **New Game.** One Player, then the same save prompt again (see below), then
  slot 1. The first-run intro movie played to its end (about 2.5 min), then
  name entry (`L`), a cutscene, every character-creator page, and the opening
  cutscene.
- **First room and doorway.** Holding the left stick right left the bedroom;
  the doorway loading screen gave way to the great hall within about 15 s.
- **Great hall.** The game offered "Do you want to skip the lessons?";
  accepting led to free roam. Movement and the pause menu worked. The right
  stick moved the camera only slightly.
- **Performance and log.** 60 vblanks/s and 30 VIF1 chains/s (30 fps). No
  SIF, SCREAM or missing-function errors; the only warning, `Unknown video
  format`, appears in every run.
- **Saving.** Answering the menu's save prompt created `BASLUS-21660` with
  `BASLUS-21660`, `icon.sys`, `list.ico` and `save00.dat`-`save03.dat` on the
  empty card; later autosaves rewrote slot files.

### Save prompt on an empty card

This was first recorded as a loop in which "Yes" wrote nothing. It is not a
defect. In the game's two-option boxes the **yellow** option is the cursor and
the purple one is not, and the "create a new save?" prompt defaults to "No".
Pressing Cross at once therefore answers "No", which shows the autosave
caution ("Retry / Continue without saving"); "Retry" returns to the prompt.

Confirmed on 2026-12-13 with an empty card and a temporary trace of the
game's save-menu getters. Moving the cursor to "Yes" ran the menu's states
0 → 1 → 2 → 50 → 3 → 4 → 5 → 7: status 4 (formatted card, no save), free
8192 KB against 1020 KB required, then `sceMcMkdir` and the writes of all
seven files, after which the game's own check reported status 6 (save
present and complete). The menu, memory-card controller and status codes are
described in [executable analysis](executable.md#memory-card-save-menu).

With this run, the root pin moved from `8de81e3` to `b365677`. The audio
hitch check was later settled by measurement; see the soak checkpoint above.

## Checkpoint: 2026-12-12, first doorway passed on the rebase candidate

The game sources were regenerated with the rebased framework (`b365677`) and
the Release runner rebuilt. The test runs below used that build:

- **Cold boot to menus.** Logos, the logo movie, the title, and the main,
  player-count and slot menus render and accept scripted input.
- **First doorway.** Loading the `L` profile ("Gentlehaven (Ruined)") starts
  in the opening bedroom. Walking right and then up triggered
  `Loading. Please wait...`, and the great hall loaded within a few seconds.
  The SIF trace shows 204 stream commands, all delivered with their packets
  freed. Handler `cid=0` was registered once and never removed. This matches
  audit finding F1: the IOP heap was exhausted, and no handler was removed.
  The heap reuse fix is in both `8de81e3` and the candidate, so this run
  cannot attribute the fix to the rebase itself.
- **Past the tutorial.** In the great hall the game offers
  "Do you want to skip the lessons?". Accepting it leads to free roam in the
  hall at 60 vblanks/s and 30 guest frames/s.
- **Save and reload.** The game autosaved after the skip. A fresh process
  loaded that save straight into the great hall.
- **Another world.** With `DPRE_START_WORLD` (below), New Game started Belle
  Chapter 1. The cutscene and the "Tag-a-Bog" mission were controllable at
  30 guest frames/s. Loading and the cutscene ran at about 26.
- **Audio production.** `PS2X_AUDIO_CAPTURE` recorded 150 s of the SPU2 mix
  over about 150 s of play. It contains title and menu music, the level load
  as a 3 s silent gap, and level music and voices without dropouts. This
  shows the upstream SPU2 path produces audio in real time. Host-side hitches
  have not been checked by ear.

The 2026-11-22 checkpoint below is kept for its trace evidence. Its
"handler removed" explanation was wrong; see [the audit](audit.md).

## Test shortcuts

Reaching gameplay by the normal route takes about five minutes, mostly the
unskippable first-run intro movie and the character creator. Three faster
routes exist:

1. **Start another chapter.** Set `DPRE_START_WORLD` to a unique part of a
   chapter name. New Game then skips the intro, creator and tutorial and
   starts that chapter, with a default-looking princess. The value must match
   exactly one chapter; otherwise the run logs the full list:
   `Beauty Beast`, `Cinderella`, `Jasmine`, `Little Mermaid` and `Snow White`
   each have `Chapter 1`-`3` and a `Test` chapter. There are also
   `Hub - Game Intro` (the default), `Hub - Ruined Castle`,
   `Hub - Boss Castle`, `Hub - Restored Castle` and `Cutscene Corridor`.
   Profile progress is not adjusted, so later-game state may be inconsistent.
   This is a test aid, not a cheat menu.
2. **Load a save.** Load Game on the `L` profile reaches the opening bedroom
   in about 75 s. Its post-tutorial autosave reaches the great hall.
3. **Skip the lessons.** After the first doorway, the game itself offers to
   skip the tutorial.

`DPRE_START_WORLD` works by rewriting the `isnewgamestartworld` field (the
third word of each 0x4C-byte chapter record) of `UNIVERSE.DDF` when
`sceCdRead` delivers that file. The format is described in
[formats](formats.md#universeddf-and-missionsddf).

`scripts\drive.ps1` drives a run through `PS2X_INPUT_FILE` and takes window
captures without taking focus:

```powershell
. .\scripts\drive.ps1
Start-Run -Name bel1 -ExtraEnv @{ DPRE_START_WORLD = "Beauty Beast - Chapter 1" }
Press Start; Press Cross; Stick -Lx 255 -Seconds 5; Shot room; Status
Stop-Run
```

Each run writes its logs, captures and a private copy of the memory card to
`.work\smoke\drive-runs\<name>`. `-SaveFrom <run>` starts from an earlier
run's card. Boot time before the first frame varies, so check with `Shot`
before relying on fixed waits. In the game's option boxes the yellow option
is the cursor; the empty-card save prompt starts on "No", so send `Press Up`
before `Press Cross` to create a save.

`scripts\soak.ps1` adds `Invoke-Soak -Minutes 10`, which plays a run that is
already in control of the player, and `Get-SoakSummary <run> -SkipLines <n>`,
which summarizes guest speed, black frames and host audio underruns and drops
from the `[perf]` lines of a run started with `PS2X_PERF_LOG=1`.

## Checkpoint: 2026-11-22, first doorway loading blocker

A bounded cold route entered the one-letter profile name `L`, completed all
character-creation pages, let the opening cinematic finish, reached the first
room, and held the left stick right in five-second segments. The second segment
entered the doorway loading screen. After another 75 seconds the spinner and
message were still rendering.

This is a live guest wait, not a process deadlock. During the wait,
`advanced_vblanks` and `vif1_chains` each continued at about 60 per second.
The final captures and trace are under the ignored
`.work/logs/gameplay-sif-trace` directory.

`PS2X_TRACE_SIF_COMMANDS=1` narrowed the failure:

1. The doorway stream request used command ID 0, packet size `0x1C`,
   destination `0x13AC80`, size `0x108`, IOP handler `0x6A0D4`, callback
   `0x26EB88`, and callback argument `0x407264`.
2. That request reached the IOP handler. Its IOP-to-EE completion command
   reported `delivered=1`; the earlier hypothesis that this particular
   completion was rejected is false.
3. More stream requests completed, then command ID 0 disappeared from the IOP
   handler table. The next `0x138`-byte request to `0x138700` and `0xF0`-byte
   request to `0x13AC80` both reported
   `SIF command had no registered IOP handler`.

The immediate follow-up is therefore the IOP SIF command-handler lifecycle,
not VU rendering or the already-delivered `0x108` completion. Determine what
removes handler 0, correct that lifecycle behavior, add a focused regression,
and verify that the transition reaches its destination. The earlier
`SCREAM Error: cause 15` occurs before the doorway sequence and is not yet
established as its cause.

The same route also confirms that `Start` pauses the opening cinematic rather
than skipping it. Automation must leave input neutral and wait for the
letterbox to disappear.

Progressive field reconstruction now keeps consecutive gameplay captures
vertically aligned; the previously reported even/odd-field jitter was not
present in this route.

## Checkpoint: 2026-11-22, first host audio

The emulated SPU2 now advances from the IOP clock and produces interleaved
48 kHz stereo PCM. It decodes PlayStation ADPCM blocks, interpolates pitched
voices, applies ADSR and per-voice/core volumes, mixes AutoDMA's planar PCM,
and preserves the NAX, ENDX and ENVX behavior used by the real sound drivers.
The runtime feeds that PCM to a double-buffered raylib stream and bounds its
queue to prevent unbounded latency.

Focused regressions cover a non-repeating ADPCM voice, ENDX, stereo mixing,
ADSR release and AutoDMA channel layout. All four IOP suites and the
475-test framework suite pass.

Two bounded retail runs provided path evidence:

- a 180-second startup/menu/movie run produced continuous non-zero peaks up
  to about 18,000, maintained frame progress and reported no queue drop,
  runtime error or SCREAM error;
- a longer scripted run reached the first playable room, produced non-zero
  output on the route, and dropped to exact zero after the game was paused
  while guest frame progress continued.

`PS2X_TRACE_AUDIO=1` prints one aggregate mixed-frame/peak report per emulated
second. It is opt-in and does not dump copyrighted audio.

This proves sample generation, host delivery and pause muting, not subjective
quality. Listening checks, the options-volume path, resume, and explicit
classification of representative bank, BGM, voice and SFX playback remain
open. Reverb, noise and other unexercised SPU2 features are not claimed.

## Checkpoint: 2026-11-22, first gameplay

### The cold-boot regression did not exist

The reported "2-5 of 9 IRX modules" was a logging artifact. Redirected stdout
was block buffered and lost its tail when the runner was killed, and
`Start-Process -RedirectStandard*` buffers again on the PowerShell side. The
supposedly failing run had all nine modules in its stderr. Stdout is now
unbuffered. When timing a boot, read the pipe directly instead of polling a
file written by `Start-Process`.

### Blockers fixed on the way to gameplay

| Symptom | Root cause |
|---|---|
| Black screen instead of every movie | `sceMpegInit` erased stream callbacks registered before it, so the player's bitstream ring never filled |
| Movie could not finish | `sceMpegGetPicture` parked the only producer thread, and nothing set the end flag that the recompiled `sceMpegIsEnd` reads |
| Movie waited forever on audio | `RegisterVblankHandler` was a no-op and SPU2 voices never advanced, so VAGSTRM never consumed data |
| Under 1 presented fps in movies | The presentation thread waited for a command buffer the game thread held open |
| Wrong VU0 vector compares (77 sites) | COP2 macro writes to VF0 replaced the constant, and macro operations never set MAC |
| Out-of-bounds read | `VCALLMSR` indexed `vi[27]` instead of reading CMSAR0 |
| Wrong float-to-int (305 sites) | `CVT.W.S` rounded to nearest; the R5900 truncates |
| Wrong unpacked colors | VIF V4-5 was not widened; VIF0 skipped compressed formats |
| Writes into the game image | MPEG stubs poked another game's libmpeg globals |
| Framework test runner crashed | Five tests sent incomplete GIF packets and indexed the empty result |

### Performance

| Change | Effect |
|---|---|
| EE and IOP schedulers no longer walk every thread on each guest call | About 20% of the game thread |
| VU1 interpreter rewritten on predecoded operations | About 2.2x on 240 captured in-game programs |
| GS FINISH and flushes no longer wait for the GPU | About 10% of the game thread |
| VIF1/VU1 runs on its own thread for this game | EE and VU work overlap |

The VU1 rewrite gives bit-identical state, memory, cycle counts and GIF output
to the previous interpreter over 400,000 random programs and the captured
programs.

Threaded VU1 is enabled by the game override because `sub_0025D408` kicks one
copied chain per frame. Set `DPRE_SYNC_VU1=1` to run it synchronously when
investigating a rendering or timing defect.

In the opening room the VU1 thread is 80-97% busy on a 9800X3D, so slower
CPUs and heavier levels should be expected to fall below 30 fps.

### Measuring

`PS2X_PROFILE_PRESENT=1` prints a line every five seconds. `vif1_chains` is
this game's true frame counter: one kick per frame. `latches` and host frames
are not frame rates, and `guest_flips` stays flat here because the game flips
without changing the framebuffer page.

### Repeatable path to gameplay

`PS2X_INPUT_FILE=<path>` replaces port-one input with one line,
`<pressed mask in hex> [lx ly rx ry]`, which is re-read at each pad poll and
needs no window focus. Use `PS2X_INPUT_FILE_2=<neutral-path>` for an explicitly
neutral second port; driving both ports duplicates menu actions.

1. Cross at the first screen, Start at the logo and at PRESS START.
2. Cross through New Game, One Player and a save slot.
3. Wait about 130 seconds; the intro cannot be skipped the first time.
4. Enter a name (the automated route uses `L`) and choose Enter.
5. From Dress style, 13 accepted Circle presses enter the opening cinematic.
   Short file-driven presses may need a visual-state retry.
6. Leave input neutral while the opening cinematic plays; Start toggles pause.
7. After the letterbox disappears, the left stick moves the player. Two
   five-second rightward segments reach the currently blocked doorway.

### Validation

- Framework suite: 478/478.
- ps2xIOP compatibility: 18/18; smoke, import and import-version suites pass.
  GS cache: 47/47. parallel-gs GPU test: passes.
- Four cold launches reached the first room at 30 fps, the last one on the
  final executable.
- The audio-output build reached first gameplay with non-silent PCM and
  muted to zero when paused.
- One non-fatal `SCREAM Error: cause 15` was logged during the long run.

## Generated-code result

The current recompiler log reports:

- 9,819 discovered functions.
- 9,690 recompiled functions.
- 129 configured/generated stubs.
- 0 decode failures.
- 0 unhandled instructions.
- 30 standalone entries.
- 247,799 additional entry points.
- 3,020 unresolved indirect-control-flow warnings.

The generated tree contains roughly 9,850 C++ source files and is about
188 MiB. It remains in `.work` because it is derived from the copyrighted
retail executable.

## Runner integration

The top-level CMake project:

- builds PS2Recomp's runtime but not its host analysis tools;
- replaces the placeholder generated registration source;
- adds the private generated headers and sources;
- uses PS2Recomp's CMake unity batches;
- keeps generated code independent of mutable runtime, GS, syscall, and
  memory headers;
- uses a runtime `Components` implementation object and stable address
  constants so runtime changes do not rebuild generated game unity files;
- names the desktop executable `DisneyPrincessRecomp`;
- enables runtime logs and a Windows console;
- configures `.work\disc\SLUS_216.60` as the default desktop ELF.

Recent fan-out measurements:

- touching `gs_frontend.h`: about 352 build steps before, 11 after;
- touching `ps2_memory.h`: about 43 runtime-local steps and no generated game
  unity rebuild;
- changing one runtime source: that object, `libps2_runtime.a`, and the runner
  link.

MinGW LTO still serializes 13 runner LTRANS jobs (52 for the framework test
executable), and the existing `GetModuleHandleW` ODR warning remains.

At `loadELF`, PS2Recomp sets `elfDirectory`, `hostRoot`, and `cdRoot` to the
ELF's parent directory. The extracted layout therefore directly services
`cdrom0:` path lookups without repacking the ISO. This game also reads raw
disc sectors, beginning with LBN `0x10`, so `scripts\run-pc.ps1` supplies the
validated original image through `DPRE_CD_IMAGE`.

## History

The sections below predate the checkpoint above and are kept as evidence.
Their speeds, blockers and open-defect statements are superseded.

## First boot evidence

The first bounded 30-second Release run reached all of these milestones:

- raylib initialized Win32, OpenGL, the default shader/font, and host audio;
- `SLUS_216.60` loaded its `0x00100000-0x004361DC` segment;
- execution started at `0x00100008`;
- the GS host allocated 640x512 and 512x128 textures;
- SIF RPC initialized;
- the runtime requested all nine disc IRX modules;
- the IOP loaded nine modules and executed the Sony sound driver;
- SCREAM printed its startup banner;
- the process remained responsive until it was stopped by PID.

The first run exposed one concrete missing input: `sceCdRead` requested sector
`0x10`, which is the ISO9660 primary volume descriptor, while no `cdImage` was
configured. The runner now wires the user's validated ISO into the existing
PS2Recomp `IoPaths.cdImage` surface. A second trace must verify the next boot
milestone.

The ISO-backed trace then exposed a game loop at `0x001D60E8-0x001D60F8`.
Retail libcdvd accepts the first asynchronous `sceCdRead` with return value 1;
an immediate retry sees the command busy and returns 0; `sceCdSync` then
observes completion. PS2Recomp copied host data synchronously and returned 1
on every retry, so the loop never ended. A CRC-scoped game override now models
that command-pending transition at the exact `sceCdRead`, `sceCdSync`, and
`sceCdDiskReady` addresses without changing other games.

Set `DPRE_TRACE_ALLOCATOR=1` before running to install a bounded, CRC-scoped
diagnostic wrapper around the game's allocator and its current retry entry.
It records at most 32 allocator snapshots and is disabled by default.
Set `DPRE_TRACE_IOP=1` to record bounded module-buffer arguments and heap
state around `sceSifLoadModuleBuffer`; this diagnostic is also disabled by
default.

The next trace found an independent heap collision. PS2Recomp configured its
HLE allocator at `0x004751E0`; the game placed its own heap descriptor at
`0x004751F0`; an HLE allocation then advanced to `0x00475260` and overwrote
the descriptor. CRC-scoped `SetupHeap`/`EndOfHeap` overrides now keep HLE
scratch allocations in the intentional post-ELF gap below `0x004751E0`,
while returning the retail heap base and limit to the game.

## Title-path and performance evidence

The timing fix has now been validated beyond its original counter:

- the global frame delta is approximately `0.033334`;
- the post-legal owner advances through states `2 -> 3 -> 0`;
- later raw-disc reads and VIF/VU/GS activity occur;
- a non-black Disney Princess title frame renders and animates;
- native-window evidence is captured with `PrintWindow`, because desktop
  `CopyFromScreen` captures are invalid when Windows rejects foreground focus.

Two R5900 floating-point defects blocked this path. `SQRT.S` was translated
from `fs` instead of its encoded `ft` operand, turning a converging arctangent
transform into unbounded recursion. After that fix, host IEEE comparisons
still treated valid PS2 exponent-255 values as NaNs. PS2-specific comparison
and MIN/MAX helpers now preserve the console's finite sign/magnitude ordering.
The framework currently passes 465 unit tests, all 46 GS/cache tests and all
four IOP suites.

## Audit of 2026-11-21

### Root cause of the slideshow

Trace hooks in the VU interpreter (`queueStore`, `queueVfWrite`,
`queueViWrite`) and in VIF1 UNPACK called `getenv()` on every write. On
Windows that searches the environment each time.

| Build | C runtime share of game-thread samples |
|---|---:|
| Before | 87.8% |
| VU hooks cached | 38.6% |
| VU and VIF1 hooks cached | No environment lookup in the top 32 symbols |

### Root cause of the texture corruption

The game sends one PACKED A+D tag with 24 registers over five `DIRECT`
commands (4, 10, 4, 6 and 1 qwords). VIF1 only continued IMAGE payloads, so it
parsed the later register values as GIF tags and dropped texture setup. It now
holds an incomplete PACKED tag until its payload is complete.

### Measured speed

Host presentation latches once per new emulated vblank, so below 60 per second
the `present` counter of `PS2X_PROFILE_GS=1` approximates vblank progress.

| Build and scene | Window | Vblanks/s | Primitives/s |
|---|---:|---:|---:|
| Before, title transition | 75-125 s | 0.76 | 4,440 |
| VU hooks cached, title | 60-95 s | 5.1 | 30,600 |
| All fixes, title | 60-75 s | 6.5 | 39,600 |
| All fixes, menus | 100-145 s | 5.8 | 37,600 |
| Required for 30 fps | | 60 | |

The scenes are not identical, so treat the improvement as roughly 7-9x. With
a 1/30 second frame delta, the current speed implies about 3 rendered frames
per second. That figure is inferred; guest frames are not counted yet.

The host was a Ryzen 7 9800X3D. The remaining game-thread time in the title
scene was about 54% GS rasterization, 38% VU1 interpretation and 8% everything
else. The last profile predates the PATH2 fix.

### Furthest verified path

One 150-second run of the final build, with no state forcing or automatic
input:

1. First memory-card check, then a black screen until a button press.
2. Title scene and PRESS START.
3. Main menu: NEW GAME, LOAD GAME, SECRETS, OPTIONS.
4. HOW MANY PLAYERS, then ONE PLAYER.
5. Second memory-card check (slow at current speed).
6. Save-slot selection, where the run ended on its time limit.

Input was posted to the game window as key messages held for 1-3 seconds.
Physical devices, short presses, audio and everything after slot selection
were not tested.

To repeat it:

```powershell
$env:PS2X_PROFILE_GS = "1"
.\scripts\run-pc.ps1 -Configuration Release
```

Press X at the black screen, Enter at the logo and at PRESS START, then X
through the menus, holding each key for 1-3 seconds. Logs, profiles and
screenshots from the audit are under `.work\logs\audit-2026-11-21`.

### Correction: there was no five-second guest stall

An earlier profile reported 465 sprite submissions that stopped after five
seconds, and concluded that the guest was stalled and that rendering cost was
not the bottleneck. Both conclusions were wrong. That run's log contains
`[sceCdRead] unresolved request` for LBN `0x10`, followed by a null indirect
call: it was launched without `DPRE_CD_IMAGE`. Always profile through
`scripts\run-pc.ps1` or set that variable, and check the log for that message.

GNU `gprof` produced an empty histogram with this MinGW toolchain. The figures
above come from external instruction-pointer sampling and the GS counters.

### Open defects

Open defects, marked where they come only from code reading, are tracked in
[TODO](../TODO.md#p0--input-and-launch-defects-found-in-the-audit).

## Boot validation protocol

Each run should be bounded and preserve its stdout/stderr log under
`.work\logs`:

1. Confirm the runtime opens `SLUS_216.60` and reports entry `0x00100008`.
2. Confirm IOP reset and ROM/module registration complete.
3. Record the first successful `sceCdSearchFile` request under `DATA`.
4. Record the first GS frame and whether a host window remains responsive.
5. Stop on the first repeated fatal error rather than masking it with a broad
   stub.
6. Patch only the demonstrated root cause, rebuild, and repeat.

After cold boot, milestones are:

- legal/logo movies;
- title screen;
- controller input;
- new-game flow;
- first playable level;
- streamed BGM and voice;
- sound-effect banks;
- memory-card create/load;
- clean shutdown.

## Validation still required

- Rerun the test suites from a clean checkout; current fixes are uncommitted.
- Play with physical keyboard and controllers, including two players.
- Save, reload, and continue.
- Play past the opening rooms and measure each world.
- Replace heuristic function discovery with a reviewed Ghidra export.
- Validate all 129 stubs against actual call paths.
- Test a Debug build, the CPU GS backend and a lower-end host.

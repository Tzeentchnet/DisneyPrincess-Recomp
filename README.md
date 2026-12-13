# Disney Princess: Enchanted Journey PS2 recompilation

This repository is a game-specific integration layer for
[PS2Recomp](https://github.com/ran-j/PS2Recomp). It validates a known USA disc,
privately extracts it, analyzes `SLUS_216.60`, generates C++, and links that
code into the PS2Recomp runtime.

The project does **not** contain or distribute the game executable, assets, or
generated C++ derived from them. You must supply your own legally obtained
disc image. Those files remain under the ignored `.work` directory.

## Status

The reproducible extraction, static analysis, and code-generation pipeline is
working. The retail ELF currently produces 9,690 recompiled functions and 129
stubs with no decoder failures or unhandled instructions. The PC build cold
boots through the logo movie, title, menus, intro movie, name entry and
character creator into the first playable room, where it holds 30 fps on a
Ryzen 7 9800X3D and RTX 5070. SPU2 ADPCM voices and streamed PCM now reach a
48 kHz host output stream, although recurring audio hitches, listening
quality, and audio options remain open. The first doorway now loads the
great hall, the game's own tutorial skip leads to free roam, and an autosave
reloads. The repository pins the framework rebased onto current upstream
PS2Recomp, on which a cold New Game reaches free roam and Belle Chapter 1
plays at 30 fps;
see [PC port status](docs/pc-port-status.md) and [TODO](TODO.md).
The Vita target is an explicit follow-on target, not a verified port.

## Prerequisites

- Python 3.10 or newer
- CMake 3.21 or newer
- Ninja
- A C++20 compiler supported by PS2Recomp
- Git
- The exact USA ISO documented in [disc layout](docs/disc-layout.md)

On Windows, install the Python dependency:

```powershell
python -m pip install -r requirements.txt
```

## Reproduce the PC build

Check out the exact framework revision this repository pins:

```powershell
.\scripts\bootstrap-framework.ps1
```

To test a framework candidate, pass `-Ref <fork branch>`, for example
`-Ref game/dpej-rebase`. Then regenerate the game sources before building.
Run the script again without `-Ref` to return to the pin.

Validate, extract, analyze, and recompile the disc:

```powershell
.\scripts\recompile.ps1 `
    -IsoPath "F:\path\to\Disney Princess - Enchanted Journey (USA).iso" `
    -Extract all `
    -Jobs 8
```

Audit the extracted asset structures:

```powershell
python .\tools\inspect_assets.py `
    --disc-root .work\disc `
    --output .work\asset-report.json
```

Build the native runner:

```powershell
.\scripts\build-pc.ps1 -Configuration Release -Jobs 8
```

Run with the validated ISO path recorded by the recompilation workflow:

```powershell
.\scripts\run-pc.ps1 -Configuration Release
```

PS2Recomp derives its emulated CD root from the boot ELF's parent directory,
so `DATA` and `MODULES` must remain beside `SLUS_216.60`.
The original image is also supplied through `DPRE_CD_IMAGE` because the game
performs raw reads of ISO metadata sectors before ordinary path lookups.
`run-pc.ps1` sets that variable. A direct launch falls back to the path
recorded in `.work\disc-image.path` and exits with an error if there is no
image.

Saves live in `.work\saves\mc0`. On first launch an existing
`.work\disc\mc0` is copied there; the original is left alone. Set
`DPRE_MC_ROOT` to use another directory.

| Input | Keyboard | XInput controller |
|---|---|---|
| Move (left stick) | W A S D | Left stick |
| D-pad | Arrow keys | D-pad |
| Cross | X or Space | A |
| Circle | C or Escape | B |
| Square | Z | X |
| Triangle | V | Y |
| L1 / R1 | Q / E | Bumpers |
| L2 / R2 | Left Shift / Right Shift | Triggers |
| Start / Select | Enter / Tab | Start / Back |

The keyboard is player one. Controller 1 is player one and controller 2 is
player two.

### Testing shortcuts

The normal route to gameplay takes about five minutes. For testing, set
`DPRE_START_WORLD` to part of a chapter name, for example
`Beauty Beast - Chapter 1`. New Game then starts that chapter directly.
`scripts\drive.ps1` scripts input and window captures for repeatable runs.
See [test shortcuts](docs/pc-port-status.md#test-shortcuts).

## Vita target

The project reserves title ID `DPRE21660`, uses
`ux0:data/DPRE21660/SLUS_216.60` as the boot ELF, and provides:

```powershell
.\scripts\build-vita.ps1 -Jobs 8
```

This requires a complete VitaSDK, a private `disc.iso` beside the extracted
tree, and the runtime dependencies listed in the
[Vita port plan](docs/vita-port.md). It has not yet been cross-compiled or run
on hardware.

## Documentation

- [Disc layout](docs/disc-layout.md)
- [Executable analysis](docs/executable.md)
- [Asset and archive formats](docs/formats.md)
- [PS2Recomp upstream patch set](docs/ps2recomp-upstream.md)
- [Potential upstream pull requests](docs/upstream.md)
- [PC port status](docs/pc-port-status.md)
- [Vita port plan](docs/vita-port.md)

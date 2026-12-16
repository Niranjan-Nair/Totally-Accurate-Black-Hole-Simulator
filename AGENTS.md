# Contributing to Totally Accurate Black Hole Simulator

Guidance for anyone changing this code, people and coding agents alike. Read [README.md](README.md) for what the project is and
[swift/docs/architecture.md](swift/docs/architecture.md) for how it fits together.

## What matters most, in order

1. **Physical accuracy.** The simulator shows what the physics gives. Never trade accuracy for speed, simplicity or looks. Every
   model cites its published source next to the code; a new one must too, and must be tested against that source or an exact
   solution. Where something is approximated or left out, say so in a comment.
2. **Visual quality.** No new artefacts: noise, banding, seams, flicker or popping. A change that alters the picture must be meant to.
3. **Performance and memory.** The app targets 30–60 fps on Apple silicon and the wallpaper a small memory footprint. Don't give
   back speed or memory that earlier work won (see `swift/docs/research/performance.md`) unless accuracy requires it.
4. **Clean code**, by the principles below.

## Principles

### Modularity

- One module, one subject. Each file holds one thing (a type, a stage, a model) and its header comment says what in one line.
- Keep each file at one level of abstraction. Higher levels come from composing lower ones: `Still.run()` reads as a list of steps;
  each step's details live in its own method; physics lives in KerrPhysics, not in the app.
- Keep coupling low. KerrPhysics never depends on the app, Metal or global state. The app reads `settings` and `preferences` only
  on the main thread.
- Make a piece easy to test on its own: pure functions for physics, small types with clear inputs and outputs.

### Simplicity

- Write the code the problem needs and no more. No speculative options, layers or abstractions; no function for every line.
- Remove dead code rather than leaving it behind. Git keeps history.
- Don't duplicate logic: share it. The one deliberate exception is physics that must run on both the CPU (KerrPhysics, Double) and
  the GPU (shaders, Float); keep the two in step and cover them with a test that compares them.
- Prefer clarity over cleverness, unless performance or accuracy demands otherwise, and then explain why in a comment.

### Readability

- Names say what a thing is or does: `circularOrbit(r)`, `geodesicRates`, `printPolarisation()`. Short is fine when it is clear.
- Physics follows the notation of its source (`r`, `a`, `q`, `Σ`, `β`, `RH`, `RIN`): short symbols are right inside formulas, with
  their meaning and units given where they are declared.
- State units: lengths and times are in M (G = c = 1) unless a name or comment says otherwise.
- Comments explain why and where from (the paper, the measurement), not what the next line does.
- One statement a line: no `;` between statements. A block stays on one line (`if done { return }`) only when it does one
  thing; otherwise it opens and closes on lines of its own.
- Space code into paragraphs: a blank line after a closing brace, before multi-line control flow (`if`, `for`, `while`, `switch`,
  `guard`), between a run of declarations and the logic beside it, before a function or type, and before a comment that starts a
  new paragraph. No blank line before a one-line `if`, `for`, `while`, `guard` or function, and never one as the first or last
  line of a block.

## How to check a change

From `swift/`:

    swift build -c release                # must build without new warnings
    swift test                            # the physics tests must all pass
    scripts/regression.sh                 # 26 reference stills and reports, against HEAD

Rendering is deterministic, so `scripts/regression.sh [BASE]` compares the working tree with a commit byte for byte: every picture,
exported file and printed number.

- **A refactor** must pass it unchanged.
- **A change to the picture or the physics** should differ only where it means to. Say what changed and show the measurement that
  justifies it (a test against a published value, an exact solution, or a convergence check).
- **A performance change** must leave the pictures identical, or show that any difference is within the model's own error;
  measure with `--bench` and `--shadebench` (see `swift/docs/command-line.md`) and with `BH_STATS=1` in the app.

Run the app (`./build.sh`, then open `Totally Accurate Black Hole Simulator.app`) for anything that changes the window, keys or live rendering. Use
`BH_HOME=some/folder` so test runs don't touch your saved settings.

## Things that are easy to break

- Stored property names of `Settings`, `Preferences`, `Wallpaper` and `Saved` are the keys of everyone's settings file and of
  `.blackhole` files. Don't rename them.
- `Uniforms` in Swift and `struct Uniforms` in `00-common.metal` must match field for field.
- The Windows version's shaders are made from the Metal files: after changing one, run `scripts/vulkan-shaders.py`
  (`swift/docs/windows.md`). A setting added to `App/Inspector.swift` goes in `Windows/Panel.swift` too.
- The shader files are joined in name order before compiling: a file can only use what earlier files declare.
- KerrPhysics is compiled with `-Ounchecked`: out-of-bounds access isn't trapped, so check indices yourself.
- The wallpaper app is the same binary under another bundle identifier (`build.sh`); code that differs between them checks
  `isWallpaper` (`main.swift`) or the bundle identifier.

## Commits

Small, focused commits whose message says what changed and why, with the measurements that back it. Development happens on the
`experimental` branch; `main` gets what has been checked.

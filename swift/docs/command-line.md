# The command line

The app's binary (`.build/release/BlackHole`, or `Totally Accurate Black Hole Simulator.app/Contents/MacOS/BlackHole`) also renders stills and runs checks.
With none of the options below it starts the app.

## What to show (`CommandLine/StartupOptions.swift`)

These start from the default settings, not from the app's saved ones, and apply in this order.

| Option | |
|---|---|
| `--look JSON` | settings by their names in `Settings/Settings.swift`, e.g. `'{"spin": 0.5, "edge": 30}'` |
| `--preset NAME` | a measured black hole: `M87*`, `Sgr A*`, `Cyg X-1`, `GRS 1915+105`, `Gaia BH3`; with `--visible` (no radio view), `--ne0`, `--rhigh`, `--beta0`, `--jet` (the radio view's plasma, over the preset's) |
| `--3c273`, `--j0529`, `--quasar`, `--gargantua` | the inspector's other presets |
| `--open FILE` | a `.blackhole` file ([file-format.md](file-format.md)) |
| `--beam B` | the radio view through a telescope's beam B µas wide (the EHT's is 20) for a preset's hole; in M for any other |
| `--phi φ` | the magnetic flux the gas carries |
| `--wall NAME`, `--wallid ID` | a saved wallpaper, with its view |
| `--export FILE` | writes what the options above set up as a `.blackhole` file, and stops |

## A still (`CommandLine/Still.swift`)

`--render out.png` renders one picture and saves it; it also prints what the readouts would show.

| Option | |
|---|---|
| `--size WxH` | the PNG's size (default 3024x1964) |
| `--ss N` | rendered N times larger each way, then scaled down (default 2) |
| `--gas 0–3` | detail of the gas map |
| `--dist M`, `--tilt rad` | where the camera is (default 22 M, 0.2 rad above the disc) |
| `--yaw rad`, `--pitch rad` | turned from where it looks by itself |
| `--speed v` | moving at v (fraction of c) along where it looks |
| `--fall s`, `--slingshot s` | after so many seconds of a fall, or of the slingshot |
| `--time s` | the disc's clock |
| `--evolve M` | how long the gas flows before the picture (default 12 M) |
| `--deep N` | with `"deep": true`: N orbits of the 3-D gas first |
| `--apple M[,M…]` | apples let go M ago; `--applefrom dist,tilt,φ` from elsewhere; `--alltiles` searches every pixel for them |
| `--samples N` | samples along each ray (default 20) |
| `--stale M` | the gas map made M earlier, as the app's every-other-frame maps are |
| `--ref W` | the width the turbulence's detail is scaled for (default the PNG's) |

### Measurements a still can print

| Option | |
|---|---|
| `--bench` | GPU time of the gas map, tracing and shading, best of several |
| `--shadebench N` | shading alone, N frames: median and quartiles |
| `--rooms` | how much room the rays' pieces needed |
| `--flux` | radio view of a preset: total flux at 230 GHz |
| `--polstats` | radio view of a preset: polarisation, β₂, the ring's diameter and the crescent fitted to it, as the EHT measures them |
| `--beamcheck` | with a beam: how far it is from the same Gaussian summed over every pixel (a beam by itself prints the ring fitted to the picture) |
| `--ringcheck` | radio view with no spin: a thin ring's ticks against [Narayan et al. 2021](https://arxiv.org/abs/2105.01804) (below) |
| `--radiogas FILE` | radio view of a preset: through a saved simulated gas (its spin must be the hole's: `--spin a`), or the formulas' flow laid on its grid (`formulas`); with `--rlow`, `--fitflux JY` (the density that gives this flux), `--gasdensity`, `--gaspolarity ±1`, `--gasstep`, `--gasrmax` |
| `--radiobench N` | with `"hotSim": true`: N frames of the radio view with its gas simulated, as the window draws them |
| `--sed` | radio view of a preset: the hot flow's spectrum (`--sedgrid nR,nθ,nDir`, `--sedpackets N`, `--sedseed N`, `--kappa`, `--kappa-eps ε`, `--kappa-rinj r`, `--kappa-where all\|jet`) |
| `--lightcurve N,dt` | with `--deep` and a radio preset: the flux as the 3-D gas evolves |
| `--flowstats` | the gas's density, field, stresses and motions by radius |
| `--windtest` | a radial field wound up by the shear alone, against the exact winding (use with `--flowstats`) |
| `--rates` | which rings set the gas's step |
| `--inflow`, `--profile`, `--vortmap FILE` | the inflow's variability; the mean profiles; a map of the eddies |
| `--vortices M`, `--track M`, `--modes r` | an eddy census every M; eddies followed; azimuthal modes at r |
| `--quiet`, `--bump amp,r0,w` | no stirring, only noise at the start; a ring of extra density |
| `--slingpath s` | where the slingshot goes (`--fps N` steps a second), and stops |
| `--flowbench`, `--boundstep`, `--untiled`, `--nobc4`, `--nocolumns`, `--noreuse` | timing, and the slower alternatives of a few GPU stages, to compare with |

`--ringcheck` wants the hot flow cut down to a ring, with nothing that the published model leaves out (`--tilt` is from the disc's plane: 1.2217 is 20° from the axis):

    BH_HOTRMIN=5.95 BH_HOTRMAX=6.05 BH_HOTSTEP=0.002 BH_NOFARADAY=1 .build/release/BlackHole --render ring.png --size 800x800 --ss 1 \
        --dist 1000 --tilt 1.2217 --ringcheck --look '{"hot":true,"pol":true,"spin":0,"fov":1.2,"hotTurb":0,"vert":0,"jet":0,"hotH":0.05,
        "rHigh":1,"magnet":0,"flow":0,"ne0":1e8,"beta0":1,"nu":1e10,"hotMass":1e6,"tbRef":1e6,"pitch":45}'

## Reports with no picture (`CommandLine/Reports.swift`)

| Option | |
|---|---|
| `--update` | installs the latest version over this one, if it is newer (`BH_FEED=url`: another description of the latest release) |
| `--presets` | what each preset sets, and what its physics gives |
| `--qsed` | the disc and corona's spectrum (`--kte keV`, `--lamp h,R` for a compact corona, `--flatlamp`) |
| `--mritest`, `--mriturb`, `--mribench` | the 3-D shearing box's checks (`Simulation/MHD3D.swift`; `--orbits N`) |
| `--mridisc`, `--mridiscturb`, `--mridiscbench`, `--mriticks` | the 3-D disc's checks (`Simulation/MHDDisc.swift`) |
| `--grtest` | the simulated gas's solver (GRMHD, `Simulation/GRMHD.swift`) against exact solutions: shocks, waves, infall, a torus at rest; and that a field alternating from cell to cell fades |
| `--grgrain FILE` | how much of a saved state alternates from cell to cell, like a chessboard, in each plane and shell |
| `--grrun FILE` | runs it, from the state in FILE if there is one, and saves it there: `BH_GR=spin,n_r,n_θ,n_φ,outer edge,squeeze,until[,charge]`, `BH_GRKEEP=M` (a packed copy each 100 M from then on) |
| `--grpack FILE --to FILE`, `--grpackcheck FILE` | packs a state as the app ships them; what packing costs |
| `--statecheck` | the 3-D disc's saved state, written and read back |

## Environment variables

| Variable | |
|---|---|
| `BH_HOME=folder` | keep settings there instead of in Application Support (test runs can't touch the real ones) |
| `BH_STATS=1` | print frame statistics once a second; `BH_TURN=1` also keeps the camera turning |
| `BH_FPSLOG=1` | log the frame rate every 2 s |
| `BH_NOSTATE=1` | don't read or save the 3-D gas's state |
| `BH_PSO=1`, `BH_CONST=1` | print each GPU stage's thread limits; the constants compiled into the shaders |

The others (`BH_HOT…`, `BH_THICK…`, `BH_DEEP…`, …) are research switches for the radio view and the 3-D gas, read through `Env`
(`Settings/Environment.swift`); each is explained where it is read.

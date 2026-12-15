@AGENTS.md

## For Claude

- Follow AGENTS.md: accuracy first, then visual quality, then performance and memory, then clean code.
- Before calling a change done, run `swift build -c release`, `swift test` and `scripts/regression.sh` (from `swift/`), and report
  their results as they came out, failures included.
- Render stills offscreen (`--render`) to look at the picture. Don't take screenshots of the user's screen.
- Run test builds with `BH_HOME` set to a scratch folder so the user's settings are never touched. Stop only the processes you
  started.
- Don't run the app with `--help`: it isn't an option, so the app would start.
- Keep the user's untracked files out of commits.

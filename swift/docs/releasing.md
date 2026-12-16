# Making a release

The version is in `swift/VERSION`; a release's tag is `v` and that. Each release has these files, under exactly these names, because
installers already downloaded look for them in GitHub's latest release:

| File | Made by | What it is |
|---|---|---|
| `TABHS-Installer-macOS.dmg` | `scripts/release-mac.sh`, in `release/` | the Mac installer (`Installer/Mac`) |
| `TABHS-macOS.zip` | the same | the two Mac apps alone, which the Mac installer fetches |
| `TABHS-Installer-Windows.exe` | the Windows workflow on the `windows` branch | the Windows installer (`Installer/Windows`), which also fetches a later one of itself |

The app looks for a newer release once a day (`Sources/BlackHole/Updates`), and when told to, fetches its installer and starts it on the
folder it is in: the Mac's with `--update FOLDER`, Windows' with `/SILENT /RELAUNCH`. So later installers have to keep understanding those.
An installer that finds the app already there offers to update it, and keeps the wallpaper at the same version.

Every installer carries the version it was made with, and installs that if it can't reach a later one: there is no internet, or the
repository is private. What it fetches is checked against the SHA-256 that GitHub gives. None of it is signed with a paid certificate,
so macOS and Windows warn about the installer the first time it is opened.

# .blackhole files

One black hole, its disc, and how and from where it is seen, in about 700 bytes. Written and read by `Settings/HoleFile.swift`
(File → Export and Open in the app; `--export` and `--open` on the command line).

The encoding is CBOR (RFC 8949), the binary counterpart of JSON (`Sources/KerrPhysics/CBOR.swift`), so any CBOR library can read
these files. Map keys are written in a fixed order, and every number is kept exactly, in the fewest bytes that hold it.

- The file: the CBOR self-describe tag 55799 (bytes `D9 D9 F7`), then a map with `format` "blackhole", `version` 1, `name`,
  `parameters` and, if there is one, `view`.
- `parameters`: settings by their names in `Settings/Settings.swift`, which gives their units (`mass` in Suns, `spin` a/M, `charge`
  Q/M, `light` in Eddington luminosities, `supply` in Suns a year, `edge` in M, …). Those left out take their defaults; unknown
  ones are ignored, so older and newer versions of the app read each other's files.
- `view`: `position` [x, y, z] in M, z along the spin; `yaw` and `pitch` in radians. There is none in a file exported during a fall.

Files are checked as they are read, with a clear error for anything malformed, and values beyond what the app can take are brought
within it.

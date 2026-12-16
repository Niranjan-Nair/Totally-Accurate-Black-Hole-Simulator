# Builds "Totally Accurate Black Hole Simulator" for Windows, in this folder: the app, what it needs beside it, and blackhole.exe, the
# same program for the command line (stills and reports). Needs Swift for Windows (swift.org/install/windows), which brings Visual
# Studio's build tools; no Vulkan SDK. `swift test` runs the physics tests.
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

swift build -c release --product BlackHole
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$bin = (swift build -c release --show-bin-path).Trim()
$app = Join-Path $PSScriptRoot "Totally Accurate Black Hole Simulator"
if (Test-Path $app) { Remove-Item -Recurse -Force $app }
New-Item -ItemType Directory $app | Out-Null

Copy-Item "$bin\BlackHole.exe" "$app\blackhole.exe"
Get-Item "$bin\BlackHole_BlackHole.resources", "$bin\BlackHole_BlackHole.bundle" -ErrorAction SilentlyContinue | Copy-Item -Recurse -Destination $app   # (named by the Swift version)
if (-not (Get-ChildItem -Recurse $app -Filter kernels.txt)) { throw "The app's resources weren't found in $bin" }

# The app itself: the same program, marked as one with a window (the PE header's subsystem: 2, not 3), so that no terminal opens with it
$bytes = [IO.File]::ReadAllBytes("$app\blackhole.exe")
$bytes[[BitConverter]::ToInt32($bytes, 0x3C) + 0x5C] = 2
[IO.File]::WriteAllBytes("$app\Totally Accurate Black Hole Simulator.exe", $bytes)

# Swift's libraries, so that it runs where Swift isn't installed
$core = Get-Command swiftCore.dll -ErrorAction SilentlyContinue
if ($core) { Copy-Item (Join-Path (Split-Path $core.Source) "*.dll") $app }
else { Write-Warning "Swift's runtime libraries weren't found: the app will only run where Swift is installed." }

foreach ($dll in "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll") {
    $file = Join-Path $env:SystemRoot "System32\$dll"
    if (Test-Path $file) { Copy-Item $file $app }
}

# The licences: the app's own, the sky data's, and those of what is built in
Copy-Item VERSION $app   # (what the app takes as its own version)
Copy-Item ..\LICENSE "$app\LICENSE.txt"
Copy-Item ..\THIRD-PARTY.md $app
New-Item -ItemType Directory "$app\licences" | Out-Null
Copy-Item Sources\GPU\vendor\imgui\LICENSE.txt "$app\licences\Dear ImGui.txt"
Copy-Item Sources\GPU\vendor\glfw\LICENSE.md "$app\licences\GLFW.txt"
Copy-Item Sources\GPU\vendor\vma\LICENSE.txt "$app\licences\Vulkan Memory Allocator.txt"
Copy-Item Sources\GPU\vendor\stb\LICENSE "$app\licences\stb.txt"
Write-Host "Built: $app"

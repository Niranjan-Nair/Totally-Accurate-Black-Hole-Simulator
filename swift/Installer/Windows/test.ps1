# Tries the installer on a real Windows, as the workflow does: installing, running, fetching a newer version, deleting itself and
# uninstalling. Needs Inno Setup's compiler, the app's folder (build.ps1) and the installer already made.
param([Parameter(Mandatory)] [string] $ISCC)
$ErrorActionPreference = "Stop"
Set-Location "$PSScriptRoot\..\.."

$name = "Totally Accurate Black Hole Simulator"
$version = (Get-Content VERSION).Trim()
$work = New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "tabhs installer test $(Get-Random)")   # (spaces, as in many users' names)
$app = "$work\app"

function Check($what, $so) { if ($so) { Write-Host "ok: $what" } else { Get-Content "$work\log.txt" -ErrorAction SilentlyContinue | Select-Object -Last 40; throw "Failed: $what" } }
function Run($file, $tasks) {
    $p = Start-Process $file -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$app`" /TASKS=`"$tasks`" /LOG=`"$work\log.txt`"" -Wait -PassThru
    Check "$(Split-Path -Leaf $file) ended well" ($p.ExitCode -eq 0)
}
function Installed { (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*" | Where-Object DisplayName -like "$name*").DisplayVersion }
function Gone($file) { for ($i = 0; $i -lt 40 -and (Test-Path $file); $i++) { Start-Sleep 1 }; -not (Test-Path $file) }

# as people get it. (The release can't be reached from here while the repository is private, or may be this version: either way, its own)
Copy-Item release\TABHS-Installer-Windows.exe "$work\mine.exe"
Run "$work\mine.exe" "deleteinstaller"
Check "version $version is installed" ((Installed) -eq $version)
Check "the installer deleted itself" (Gone "$work\mine.exe")
Check "a Start menu shortcut" (Test-Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\$name.lnk")
Check ".blackhole files open in it" ((Get-ItemProperty "HKCU:\Software\Classes\TABHS.blackhole\shell\open\command")."(default)" -eq "`"$app\$name.exe`" `"%1`"")
$env:BH_HOME = "$work\settings"
$said = & "$app\blackhole.exe" --presets   # (all of it: cut short, the program would seem to fail)
Check "the installed app runs" ($LASTEXITCODE -eq 0 -and $said)

# an old installer, with a server that stands in for GitHub: it should end with the newer version, or with its own if the download is damaged
$server = Start-Process python -ArgumentList "-m http.server 8765 --bind 127.0.0.1" -WorkingDirectory $work -PassThru -WindowStyle Hidden
try {
    Copy-Item release\TABHS-Installer-Windows.exe $work
    & $ISCC /Q /DVersion=0.0.1 /DFeed=http://127.0.0.1:8765/latest.json /DOutput=old Installer\Windows\TABHS.iss
    Check "the old installer was made" ($LASTEXITCODE -eq 0)
    Move-Item release\old.exe $work

    $hash = (Get-FileHash "$work\TABHS-Installer-Windows.exe" -Algorithm SHA256).Hash.ToLower()
    function Remove { Start-Process "$app\unins000.exe" -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES" -Wait; Check "removed" ((Gone "$app\blackhole.exe") -and -not (Installed)) }
    Remove
    foreach ($case in @(("0" * 64), "0.0.1"), @($hash, $version)) {
        # (as GitHub writes it)
        @{ tag_name = "v$version"; assets = @([ordered]@{ name = "TABHS-Installer-macOS.dmg"; digest = "sha256:wrong"; browser_download_url = "http://wrong/" },
            [ordered]@{ name = "TABHS-Installer-Windows.exe"; digest = "sha256:$($case[0])"; browser_download_url = "http://127.0.0.1:8765/TABHS-Installer-Windows.exe" }) } |
            ConvertTo-Json -Depth 4 -Compress | Set-Content "$work\latest.json"
        Run "$work\old.exe" ""
        Check "the old installer ended with version $($case[1])" ((Installed) -eq $case[1])
    }
    Check "it wasn't deleted, as it wasn't asked to be" (-not (Gone "$work\old.exe"))

    # an old installer that can't reach a newer version leaves the one in place
    Set-Content "$work\latest.json" "{}"
    $p = Start-Process "$work\old.exe" -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /DIR=`"$app`"" -Wait -PassThru
    Check "an old installer doesn't replace a newer version" ($p.ExitCode -ne 0 -and (Installed) -eq $version)

    # the app updating itself: 0.0.1 in place, whose own --update fetches the newer installer and starts it
    Remove
    Run "$work\old.exe" ""
    Set-Content "$app\VERSION" "0.0.1"   # (the old installer was made from this version's files)
    @{ tag_name = "v$version"; assets = @(@{ name = "TABHS-Installer-Windows.exe"; digest = "sha256:$hash"; browser_download_url = "http://127.0.0.1:8765/TABHS-Installer-Windows.exe" }) } |
        ConvertTo-Json -Depth 4 -Compress | Set-Content "$work\latest.json"
    $env:BH_FEED = "http://127.0.0.1:8765/latest.json"
    $said = & "$app\blackhole.exe" --update
    $said | Write-Host
    Check "the app fetched its update" ($LASTEXITCODE -eq 0 -and "$said" -match "installer has started")
    for ($i = 0; $i -lt 60 -and (Installed) -ne $version; $i++) { Start-Sleep 1 }
    Check "and is now version $version" ((Installed) -eq $version)
    for ($i = 0; $i -lt 60 -and (Get-Content "$app\VERSION").Trim() -ne $version; $i++) { Start-Sleep 1 }
    Check "with its files" ((Get-Content "$app\VERSION").Trim() -eq $version)
    Start-Sleep 15   # (it opens the app again, which can't show a picture here)
    Get-Process | Where-Object Path -like "$app*" | Stop-Process -Force
    $said = & "$app\blackhole.exe" --update
    Check "it then says it is the latest" ($LASTEXITCODE -eq 0 -and "$said" -match "This is the latest version")
}
finally { Stop-Process $server }

Start-Process "$app\unins000.exe" -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES" -Wait
Check "uninstalled" ((Gone "$app\blackhole.exe") -and -not (Installed))

; The Windows installer, TABHS-Installer-Windows.exe, made with Inno Setup (jrsoftware.org) from the folder build.ps1 puts together:
;
;     ISCC Installer\Windows\TABHS.iss        (from swift\, after build.ps1)
;
; It installs for the current user, so Windows asks for no administrator, then fetches the installer of the latest GitHub release if that
; is newer, and runs it over the first with the same choices. So with no internet there is still a working app. Version and Feed can be given
; with /D, which is how the workflow tries that.

#ifndef Version
  #define VersionFile FileOpen("..\..\VERSION")
  #define Version Trim(FileRead(VersionFile))
  #expr FileClose(VersionFile)
#endif
#ifndef Feed
  #define Feed "https://api.github.com/repos/Niranjan-Nair/Totally-Accurate-Black-Hole-Simulator/releases/latest"
#endif
#ifndef Output
  #define Output "TABHS-Installer-Windows"
#endif
#define Name "Totally Accurate Black Hole Simulator"

[Setup]
AppId={{6B0E4C1E-52F4-4B0B-9C7B-7A3D5C0E91B4}
AppName={#Name}
AppVersion={#Version}
AppVerName={#Name} {#Version}
VersionInfoVersion={#Version}
SetupIconFile=..\..\Icons\App.ico
UninstallDisplayIcon={app}\{#Name}.exe
DefaultDirName={autopf}\{#Name}
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
DisableProgramGroupPage=yes
ChangesAssociations=yes
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir=..\..\release
OutputBaseFilename={#Output}

[Tasks]
Name: desktopicon; Description: "Put a shortcut on the desktop"
Name: deleteinstaller; Description: "Delete this installer when done"

[InstallDelete]
; (an earlier version's, which may have had files that this one doesn't)
Type: filesandordirs; Name: "{app}\BlackHole_BlackHole.bundle"
Type: filesandordirs; Name: "{app}\BlackHole_BlackHole.resources"

[Files]
Source: "..\..\{#Name}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{autoprograms}\{#Name}"; Filename: "{app}\{#Name}.exe"
Name: "{autodesktop}\{#Name}"; Filename: "{app}\{#Name}.exe"; Tasks: desktopicon

[Registry]
; .blackhole files open in the app
Root: HKA; Subkey: "Software\Classes\.blackhole"; ValueType: string; ValueData: "TABHS.blackhole"; Flags: uninsdeletevalue uninsdeletekeyifempty
Root: HKA; Subkey: "Software\Classes\TABHS.blackhole"; ValueType: string; ValueData: "Black Hole"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\TABHS.blackhole\DefaultIcon"; ValueType: string; ValueData: "{app}\{#Name}.exe,0"
Root: HKA; Subkey: "Software\Classes\TABHS.blackhole\shell\open\command"; ValueType: string; ValueData: """{app}\{#Name}.exe"" ""%1"""

[Run]
Filename: "{app}\{#Name}.exe"; Description: "Open the simulator"; Flags: postinstall nowait skipifsilent

[Code]
const
  Asset = 'TABHS-Installer-Windows.exe';

var
  DeleteSelf: Boolean;

{ The text between the quotes that follow Key, looked for after From; '' if there is none }
function Value(const Text, Key: String; From: Integer): String;
var
  Rest: String;
  At: Integer;
begin
  Result := '';
  Rest := Copy(Text, From, Length(Text));
  At := Pos('"' + Key + '"', Rest);
  if At = 0 then Exit;
  Rest := Copy(Rest, At + Length(Key) + 2, Length(Rest));
  At := Pos('"', Rest);
  if At = 0 then Exit;
  Rest := Copy(Rest, At + 1, Length(Rest));
  Result := Copy(Rest, 1, Pos('"', Rest) - 1);
end;

function IsNewer(const Other: String): Boolean;
var
  Theirs, Ours: Int64;
begin
  Result := StrToVersion(Other, Theirs) and StrToVersion('{#Version}', Ours) and (ComparePackedVersion(Theirs, Ours) > 0);
end;

{ Fetches and runs the latest release's installer, if it is newer. Whatever goes wrong, the version installed already stays. }
procedure Update;
var
  Answer: AnsiString;
  Text, Latest, Digest, Url, Options: String;
  At, Code: Integer;
begin
  try
    WizardForm.StatusLabel.Caption := 'Looking for the latest version...';
    DownloadTemporaryFile('{#Feed}', 'latest.json', '', nil);
    if not LoadStringFromFile(ExpandConstant('{tmp}\latest.json'), Answer) then Exit;
    Text := String(Answer);
    Latest := Value(Text, 'tag_name', 1);
    if Copy(Latest, 1, 1) = 'v' then Delete(Latest, 1, 1);
    Log('Latest version: ' + Latest + '; this one: {#Version}');
    if not IsNewer(Latest) then Exit;

    At := Pos('"' + Asset + '"', Text);
    if At = 0 then Exit;
    Digest := Value(Text, 'digest', At);
    Url := Value(Text, 'browser_download_url', At);
    if (Pos('sha256:', Digest) <> 1) or (Url = '') then Exit;

    WizardForm.StatusLabel.Caption := 'Downloading version ' + Latest + '...';
    DownloadTemporaryFile(Url, Asset, Copy(Digest, 8, 64), nil);   { (fails if its SHA-256 isn't the one given) }
    WizardForm.StatusLabel.Caption := 'Installing version ' + Latest + '...';
    Options := '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR="' + ExpandConstant('{app}') + '" /TASKS="';
    if WizardIsTaskSelected('desktopicon') then Options := Options + 'desktopicon';
    if not Exec(ExpandConstant('{tmp}\' + Asset), Options + '"', '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
      Log('The latest version could not be installed: ' + IntToStr(Code));
  except
    Log('Keeping the version carried: ' + GetExceptionMessage);
  end;
end;

procedure CurStepChanged(Step: TSetupStep);
begin
  if Step = ssPostInstall then Update;
  if Step = ssDone then DeleteSelf := WizardIsTaskSelected('deleteinstaller');
end;

{ A program can't delete itself while it runs: a hidden prompt tries once a second until it can, for up to a minute }
procedure DeinitializeSetup;
var
  Me: String;
  Code: Integer;
begin
  if not DeleteSelf then Exit;
  Me := '"' + ExpandConstant('{srcexe}') + '"';
  Exec(ExpandConstant('{cmd}'), '/C "for /L %i in (1,1,60) do if exist ' + Me + ' (del /F ' + Me + ' 2>nul & ping -n 2 127.0.0.1 >nul)"', ExpandConstant('{sys}'), SW_HIDE, ewNoWait, Code);
end;

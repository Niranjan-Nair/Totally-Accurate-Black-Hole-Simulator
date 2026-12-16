; The Windows installer, TABHS-Installer-Windows.exe, made with Inno Setup (jrsoftware.org) from the folder build.ps1 puts together:
;
;     ISCC Installer\Windows\TABHS.iss        (from swift\, after build.ps1)
;
; It installs for the current user, so Windows asks for no administrator. If the latest GitHub release is newer, it fetches that one's
; installer, and runs it over what it installed itself, with the same choices: so with no internet there is still a working app. A copy
; already there is updated, or left alone if it is the latest and the user says so. Version and Feed can be given with /D, which is how
; the workflow tries that.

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
#define Id "{6B0E4C1E-52F4-4B0B-9C7B-7A3D5C0E91B4}"
#define Name "Totally Accurate Black Hole Simulator"

[Setup]
AppId={{#Id}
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
Filename: "{app}\{#Name}.exe"; Flags: nowait; Check: Relaunch

[Code]
const
  Asset = 'TABHS-Installer-Windows.exe';

var
  DeleteSelf: Boolean;
  Mine, Latest, Digest, Url: String;   { the version in place ('': none), and the latest release's, if it could be looked up }
  Fetched: Boolean;
  DownloadPage: TDownloadWizardPage;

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

function IsNewer(const A, B: String): Boolean;
var
  X, Y: Int64;
begin
  Result := StrToVersion(A, X) and StrToVersion(B, Y) and (ComparePackedVersion(X, Y) > 0);
end;

{ The newest version to be had: the latest release's, or the one carried }
function Newest: String;
begin
  Result := '{#Version}';
  if IsNewer(Latest, Result) then Result := Latest;
end;

procedure LookUp;
var
  Answer: AnsiString;
  Text: String;
  At: Integer;
begin
  try
    DownloadTemporaryFile('{#Feed}', 'latest.json', '', nil);
    if not LoadStringFromFile(ExpandConstant('{tmp}\latest.json'), Answer) then Exit;
    Text := String(Answer);
    At := Pos('"' + Asset + '"', Text);
    if At = 0 then Exit;
    Digest := Value(Text, 'digest', At);
    Url := Value(Text, 'browser_download_url', At);
    if (Pos('sha256:', Digest) <> 1) or (Url = '') then Exit;
    Latest := Value(Text, 'tag_name', 1);
    if Copy(Latest, 1, 1) = 'v' then Delete(Latest, 1, 1);
  except
    Log('The latest version could not be looked up: ' + GetExceptionMessage);
  end;
end;

function InitializeSetup: Boolean;
var
  Ask: String;
begin
  Result := True;
  RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#Id}_is1', 'DisplayVersion', Mine);
  LookUp;
  Log('In place: ' + Mine + '; latest: ' + Latest + '; carried: {#Version}');
  if (Mine = '') or IsNewer(Newest, Mine) then Exit;

  if IsNewer(Mine, Newest) then Ask := 'Version ' + Mine + ', which is installed, is newer than this one, ' + Newest + '. Replace it?'
  else if Latest = '' then Ask := 'Version ' + Mine + ' is already installed. Install it again?'
  else Ask := 'The latest version, ' + Mine + ', is already installed. Install it again?';

  { (unattended, the same version is installed again, but never an older one) }
  if WizardSilent then Result := not IsNewer(Mine, Newest)
  else Result := MsgBox(Ask, mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
end;

procedure InitializeWizard;
begin
  DownloadPage := CreateDownloadPage('Downloading', 'The latest version is being fetched.', nil);
end;

function IsUpdate: Boolean;
begin
  Result := (Mine <> '') and IsNewer(Newest, Mine);
end;

procedure CurPageChanged(Page: Integer);
begin
  if (Page = wpReady) and IsUpdate then WizardForm.NextButton.Caption := '&Update';
end;

function UpdateReadyMemo(Space, NewLine, UserInfo, Dir, SetupType, Components, Group, Tasks: String): String;
begin
  if IsUpdate then Result := 'Updates version ' + Mine + ' to ' + Newest + '. Your settings stay.'
  else Result := 'Installs version ' + Newest + '.';
  if Dir <> '' then Result := Result + NewLine + NewLine + Dir;
  if Tasks <> '' then Result := Result + NewLine + NewLine + Tasks;
end;

{ Before installing: fetches the latest release's installer, if it is newer than this one }
function NextButtonClick(Page: Integer): Boolean;
begin
  Result := True;
  if (Page <> wpReady) or not IsNewer(Latest, '{#Version}') then Exit;

  DownloadPage.Clear;
  DownloadPage.Add(Url, Asset, Copy(Digest, 8, 64));   { (fails if its SHA-256 isn't the one given) }
  DownloadPage.Show;
  try
    try
      DownloadPage.Download;
      Fetched := True;
    except
      Log('The latest version could not be fetched: ' + GetExceptionMessage);

      { then the version carried is installed, unless a later one is in place }
      if (Mine <> '') and IsNewer(Mine, '{#Version}') then begin
        SuppressibleMsgBox('Version ' + Latest + ' could not be downloaded. Yours is unchanged.', mbError, MB_OK, IDOK);
        Result := False;
      end;
    end;
  finally
    DownloadPage.Hide;
  end;
end;

{ Runs the installer fetched over what was just installed, with the same choices. If it fails, the version carried is there }
procedure Update;
var
  Options: String;
  Code: Integer;
begin
  WizardForm.StatusLabel.Caption := 'Installing version ' + Latest + '...';
  Options := '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR="' + ExpandConstant('{app}') + '" /TASKS="';
  if WizardIsTaskSelected('desktopicon') then Options := Options + 'desktopicon';
  if not Exec(ExpandConstant('{tmp}\' + Asset), Options + '"', '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
    Log('The latest version could not be installed: ' + IntToStr(Code));
end;

procedure CurStepChanged(Step: TSetupStep);
begin
  if (Step = ssPostInstall) and Fetched then Update;
  if Step = ssDone then DeleteSelf := WizardIsTaskSelected('deleteinstaller');
end;

{ /RELAUNCH: the app started this to update itself, and is opened again }
function Relaunch: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/RELAUNCH') = 0 then Result := True;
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

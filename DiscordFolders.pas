{ ---------------------------------------------------------------------------
  DiscordFolders

  Forked from Drover's DiscordFolders.pas.  It knows where Discord Phoenix
  lives instead of the classic Electron Discord layout:

    * standalone installer:  %LOCALAPPDATA%\DiscordPhoenix\app
    * registry:              HKCU\...\Uninstall\DiscordPhoenix\InstallLocation
    * early access payload:  %LOCALAPPDATA%\Discord\phoenix-*

  The runtime executable name is read from discord-packaging.json, with the
  usual Discord*.exe names as fallback.
  --------------------------------------------------------------------------- }

unit DiscordFolders;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, PhoenixPaths;

const
  PHOENIX_UNINSTALL_KEY =
    'Software\Microsoft\Windows\CurrentVersion\Uninstall\DiscordPhoenix';
  SUNBIRD_FILENAME = 'sunbird.exe';

type
  TPhoenixInstall = record
    Found: Boolean;
    AppDir: UnicodeString;     { no trailing backslash }
    Runtime: UnicodeString;    { file name, e.g. DiscordDevelopment.exe }
    Sunbird: UnicodeString;    { full path, may be empty }
  end;

  TFindDataW = record
    dwFileAttributes: DWORD;
    ftCreationTime: FILETIME;
    ftLastAccessTime: FILETIME;
    ftLastWriteTime: FILETIME;
    nFileSizeHigh: DWORD;
    nFileSizeLow: DWORD;
    dwReserved0: DWORD;
    dwReserved1: DWORD;
    cFileName: array[0..MAX_PATH - 1] of WideChar;
    cAlternateFileName: array[0..13] of WideChar;
  end;

const
  PHOENIX_RUNTIME_NAMES: array[0..3] of string =
    ('DiscordDevelopment.exe', 'Discord.exe', 'DiscordCanary.exe',
     'DiscordPTB.exe');

function IsPhoenixRuntimeName(const Name: UnicodeString): Boolean;
function IsPhoenixPath(const Path: UnicodeString): Boolean;
function RuntimeFromDir(const AppDir: UnicodeString): UnicodeString;
function FindPhoenixInstall(out Info: TPhoenixInstall): Boolean;
function GetSunbirdPath: UnicodeString;

implementation

function FindFirstFileW(lpFileName: LPCWSTR; lpFindFileData: Pointer): THandle;
  stdcall; external 'kernel32.dll';
function FindNextFileW(hFindFile: THandle; lpFindFileData: Pointer): BOOL;
  stdcall; external 'kernel32.dll';
function FindCloseW(hFindFile: THandle): BOOL;
  stdcall; external 'kernel32.dll' name 'FindClose';

function IsPhoenixRuntimeName(const Name: UnicodeString): Boolean;
var
  I: Integer;
begin
  for I := Low(PHOENIX_RUNTIME_NAMES) to High(PHOENIX_RUNTIME_NAMES) do
    if EqualIW(Name, UnicodeString(PHOENIX_RUNTIME_NAMES[I])) then
      Exit(True);
  Result := False;
end;

function IsPhoenixPath(const Path: UnicodeString): Boolean;
var
  Lower: UnicodeString;
begin
  Lower := LowerW(Path);
  Result := (Pos('\discordphoenix\', Lower) > 0) or
            (Pos('\phoenix-', Lower) > 0);
end;

function RuntimeFromPackaging(const AppDir: UnicodeString): UnicodeString;
var
  Data, Value: RawByteString;
  P, Q: Integer;
begin
  Result := '';
  if not ReadFileBytesW(PathJoinW(AppDir, 'discord-packaging.json'),
    16 * 1024 * 1024, Data) then
    Exit;
  P := Pos('"runtime_executable"', Data);
  if P = 0 then
    Exit;
  Inc(P, Length('"runtime_executable"'));
  while (P <= Length(Data)) and (Data[P] in [' ', #9, #13, #10]) do
    Inc(P);
  if (P > Length(Data)) or (Data[P] <> ':') then
    Exit;
  Inc(P);
  while (P <= Length(Data)) and (Data[P] in [' ', #9, #13, #10]) do
    Inc(P);
  if (P > Length(Data)) or (Data[P] <> '"') then
    Exit;
  Inc(P);
  Q := P;
  while (Q <= Length(Data)) and (Data[Q] <> '"') do
    Inc(Q);
  if Q > Length(Data) then
    Exit;
  Value := Copy(Data, P, Q - P);
  Result := UTF8ToW(Value);
end;

function RuntimeFromDir(const AppDir: UnicodeString): UnicodeString;
var
  I: Integer;
  Candidate: UnicodeString;
begin
  Result := RuntimeFromPackaging(AppDir);
  if Result <> '' then
  begin
    if FileExistsW(PathJoinW(AppDir, Result)) then
      Exit;
    Result := '';
  end;

  for I := Low(PHOENIX_RUNTIME_NAMES) to High(PHOENIX_RUNTIME_NAMES) do
  begin
    Candidate := UnicodeString(PHOENIX_RUNTIME_NAMES[I]);
    if FileExistsW(PathJoinW(AppDir, Candidate)) then
      Exit(Candidate);
  end;
  Result := '';
end;

function VersionRankW(const Name: UnicodeString): Integer;
var
  I, P, Part: Integer;
  Nums: array[0..2] of Integer;
  C: WideChar;
begin
  Result := 0;
  P := 0;
  for I := Length(Name) downto 1 do
    if Name[I] = '-' then
    begin
      P := I;
      Break;
    end;
  if P = 0 then
    Exit;
  Nums[0] := 0;
  Nums[1] := 0;
  Nums[2] := 0;
  Part := 0;
  for I := P + 1 to Length(Name) do
  begin
    C := Name[I];
    if (C >= '0') and (C <= '9') then
      Nums[Part] := Nums[Part] * 10 + (Ord(C) - Ord('0'))
    else if (C = '.') and (Part < 2) then
      Inc(Part)
    else
      Break;
  end;
  Result := Nums[0] * 1000000 + Nums[1] * 1000 + Nums[2];
end;

function FindNewestPhoenixSubdir(const BaseDir: UnicodeString;
  out SubDir: UnicodeString): Boolean;
var
  Mask: UnicodeString;
  H: THandle;
  Fd: TFindDataW;
  Rank, Best: Integer;
  BestName: UnicodeString;
begin
  SubDir := '';
  Best := -1;
  BestName := '';
  Mask := PathJoinW(BaseDir, 'phoenix-*');
  H := FindFirstFileW(PW(Mask), @Fd);
  if H = INVALID_HANDLE_VALUE then
    Exit(False);
  try
    repeat
      if (Fd.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
      begin
        Rank := VersionRankW(BufferToW(@Fd.cFileName[0], MAX_PATH));
        if Rank > Best then
        begin
          Best := Rank;
          BestName := BufferToW(@Fd.cFileName[0], MAX_PATH);
        end;
      end;
    until not FindNextFileW(H, @Fd);
  finally
    FindCloseW(H);
  end;
  if BestName = '' then
    Exit(False);
  SubDir := PathJoinW(BaseDir, BestName);
  Result := True;
end;

function AppDirFromRegistry: UnicodeString;
var
  Value: UnicodeString;
begin
  if ReadRegStringW(PHOENIX_UNINSTALL_KEY, 'InstallLocation', Value) then
    Result := Value
  else
    Result := '';
end;

function GetSunbirdPath: UnicodeString;
var
  Candidate: UnicodeString;
begin
  Result := '';
  Candidate := PathJoinW(PathJoinW(GetLocalAppDataW, 'Sunbird'),
    SUNBIRD_FILENAME);
  if FileExistsW(Candidate) then
    Result := Candidate;
end;

function FindPhoenixInstall(out Info: TPhoenixInstall): Boolean;
var
  Local, Candidate, Runtime, SubDir: UnicodeString;
  I: Integer;
  Bases: array[0..2] of string;
begin
  Info.Found := False;
  Info.AppDir := '';
  Info.Runtime := '';
  Info.Sunbird := '';
  Local := GetLocalAppDataW;

  { 1. Standalone Phoenix installation. }
  if Local <> '' then
  begin
    Candidate := PathJoinW(PathJoinW(Local, 'DiscordPhoenix'), 'app');
    if DirExistsW(Candidate) then
    begin
      Runtime := RuntimeFromDir(Candidate);
      if Runtime <> '' then
      begin
        Info.AppDir := Candidate;
        Info.Runtime := Runtime;
      end;
    end;
  end;

  { 2. InstallLocation from the uninstall key. }
  if Info.AppDir = '' then
  begin
    Candidate := AppDirFromRegistry;
    if (Candidate <> '') and DirExistsW(Candidate) then
    begin
      Runtime := RuntimeFromDir(Candidate);
      if Runtime <> '' then
      begin
        Info.AppDir := Candidate;
        Info.Runtime := Runtime;
      end;
    end;
  end;

  { 3. Early access: %LOCALAPPDATA%\Discord\phoenix-* etc. }
  if (Info.AppDir = '') and (Local <> '') then
  begin
    Bases[0] := 'Discord';
    Bases[1] := 'DiscordCanary';
    Bases[2] := 'DiscordPTB';
    for I := 0 to 2 do
    begin
      Candidate := PathJoinW(Local, UnicodeString(Bases[I]));
      if FindNewestPhoenixSubdir(Candidate, SubDir) then
      begin
        Runtime := RuntimeFromDir(SubDir);
        if Runtime <> '' then
        begin
          Info.AppDir := SubDir;
          Info.Runtime := Runtime;
          Break;
        end;
      end;
    end;
  end;

  if Info.AppDir = '' then
    Exit(False);

  Info.Sunbird := GetSunbirdPath;
  Info.Found := True;
  Result := True;
end;

end.

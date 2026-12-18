{ ---------------------------------------------------------------------------
  PhoenixInstall

  Install / uninstall logic for the Phoenix fork.  It mirrors what Drover's
  installer does, adjusted for a client that has to be started through Sunbird
  with an injected payload instead of a side-loaded version.dll:

    * copies drover-launcher.exe, drover.dll, drover.ini and drover-packet.bin
      into %LOCALAPPDATA%\DroverPhoenix
    * points every Sunbird shortcut at the launcher
    * points HKCU\...\Run\Sunbird at the launcher with --quiet
    * keeps an UTF-8 backup of every changed shortcut / registry value

  The backup is a simple text file so that Unicode paths survive without an
  external JSON or INI codec.
  --------------------------------------------------------------------------- }

unit PhoenixInstall;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, Classes, ActiveX, ShlObj,
  Options, DiscordFolders, PhoenixPaths, PhoenixProcess;

type
  TShortcutBackup = record
    Path: UnicodeString;
    Target: UnicodeString;
    Args: UnicodeString;
    WorkDir: UnicodeString;
  end;
  TShortcutBackupArray = array of TShortcutBackup;

  TInstallBackup = class
  public
    Shortcuts: TShortcutBackupArray;
    RunExisted: Boolean;
    RunName: UnicodeString;
    RunValue: UnicodeString;

    procedure Load(const FileName: UnicodeString);
    procedure Save(const FileName: UnicodeString);
    { Converts the drover-backup.json written by the earlier C launcher
      version, so uninstalling still restores the original Sunbird targets. }
    procedure ImportLegacyJson(const FileName: UnicodeString);
    function HasShortcut(const Path: UnicodeString): Boolean;
  end;

function GetInstallDir: UnicodeString;
function GetInstalledIniPath: UnicodeString;
function InstallDroverPhoenix(const SourceDir: UnicodeString;
  const Opt: TDroverOptions; out ErrText: UnicodeString): Boolean;
function UninstallDroverPhoenix(out ErrText: UnicodeString): Boolean;

implementation

const
  RUN_KEY = 'Software\Microsoft\Windows\CurrentVersion\Run';
  BACKUP_FILENAME = 'drover-backup.txt';
  SLGP_RAWPATH = $00000004;

{ ------------------------------------------------------------------------- }
{ backup                                                                    }
{ ------------------------------------------------------------------------- }

procedure TInstallBackup.Load(const FileName: UnicodeString);
var
  Data: RawByteString;
  Text: UnicodeString;
  P, N, Cur, LineStart, LineEnd: Integer;
  Line, Key, Value, Field, Number: UnicodeString;
  Entry: TShortcutBackup;
begin
  SetLength(Shortcuts, 0);
  RunExisted := False;
  RunName := '';
  RunValue := '';

  if not ReadFileBytesW(FileName, 16 * 1024 * 1024, Data) then
    Exit;
  Text := UTF8ToW(Data);
  if (Length(Text) > 0) and (Text[1] = #$FEFF) then
    Delete(Text, 1, 1);

  Cur := 1;
  while Cur <= Length(Text) do
  begin
    LineStart := Cur;
    while (Cur <= Length(Text)) and (Text[Cur] <> #13) and
          (Text[Cur] <> #10) do
      Inc(Cur);
    LineEnd := Cur - 1;
    if (Cur <= Length(Text)) and (Text[Cur] = #13) then
      Inc(Cur);
    if (Cur <= Length(Text)) and (Text[Cur] = #10) then
      Inc(Cur);

    Line := Copy(Text, LineStart, LineEnd - LineStart + 1);
    if Line <> '' then
    begin
      P := Pos('=', Line);
      if P = 0 then
        Continue;
      Key := Copy(Line, 1, P - 1);
      Value := Copy(Line, P + 1, MaxInt);

      if EqualIW(Key, 'run_existed') then
        RunExisted := (Value = '1')
      else if EqualIW(Key, 'run_name') then
        RunName := Value
      else if EqualIW(Key, 'run_value') then
        RunValue := Value
      else if StartsWithIW(Key, 'shortcut') then
      begin
        P := Pos('_', Key);
        if P = 0 then
          Continue;
        Number := Copy(Key, 9, P - 9);
        N := StrToIntDef(string(Number), -1);
        if N < 0 then
          Continue;
        while Length(Shortcuts) <= N do
        begin
          Entry.Path := '';
          Entry.Target := '';
          Entry.Args := '';
          Entry.WorkDir := '';
          SetLength(Shortcuts, Length(Shortcuts) + 1);
          Shortcuts[High(Shortcuts)] := Entry;
        end;
        Field := Copy(Key, P + 1, MaxInt);
        if EqualIW(Field, 'path') then
          Shortcuts[N].Path := Value
        else if EqualIW(Field, 'target') then
          Shortcuts[N].Target := Value
        else if EqualIW(Field, 'args') then
          Shortcuts[N].Args := Value
        else if EqualIW(Field, 'workdir') then
          Shortcuts[N].WorkDir := Value;
      end;
    end;
  end;
end;

procedure TInstallBackup.Save(const FileName: UnicodeString);
var
  Text: UnicodeString;
  I: Integer;
begin
  Text := 'drover-backup-v1'#13#10;
  if RunExisted then
    Text := Text + 'run_existed=1'#13#10
  else
    Text := Text + 'run_existed=0'#13#10;
  Text := Text + 'run_name=' + RunName + #13#10;
  Text := Text + 'run_value=' + RunValue + #13#10;
  Text := Text + 'shortcuts=' + IntToStr(Length(Shortcuts)) + #13#10;
  for I := 0 to High(Shortcuts) do
  begin
    Text := Text + 'shortcut' + IntToStr(I) + '_path=' +
      Shortcuts[I].Path + #13#10;
    Text := Text + 'shortcut' + IntToStr(I) + '_target=' +
      Shortcuts[I].Target + #13#10;
    Text := Text + 'shortcut' + IntToStr(I) + '_args=' +
      Shortcuts[I].Args + #13#10;
    Text := Text + 'shortcut' + IntToStr(I) + '_workdir=' +
      Shortcuts[I].WorkDir + #13#10;
  end;
  { Written as UTF-8 bytes through the Unicode API, so a profile folder with
    non-ASCII characters in its name works too. }
  WriteFileBytesW(FileName, WToUTF8(Text));
end;

function JsonUnescape(const S: UnicodeString): UnicodeString;
var
  I: Integer;
  C: WideChar;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    C := S[I];
    if (C = '\') and (I < Length(S)) then
    begin
      Inc(I);
      case S[I] of
        'n': Result := Result + #10;
        'r': Result := Result + #13;
        't': Result := Result + #9;
        'u':
          begin
            if I + 4 <= Length(S) then
              Inc(I, 4);
          end;
      else
        Result := Result + S[I];
      end;
    end
    else
      Result := Result + C;
    Inc(I);
  end;
end;

function JsonReadStringAt(const T: UnicodeString; var P: Integer;
  const Key: UnicodeString; out Value: UnicodeString): Boolean;
var
  KeyPos, ColonPos, Q, Start: Integer;
begin
  Result := False;
  Value := '';
  KeyPos := Pos('"' + Key + '"', Copy(T, P, MaxInt));
  if KeyPos = 0 then
    Exit;
  KeyPos := P + KeyPos - 1;
  ColonPos := Pos(':', Copy(T, KeyPos + Length(Key) + 2, MaxInt));
  if ColonPos = 0 then
    Exit;

  { Position of the ':' that follows the key. }
  Q := KeyPos + Length(Key) + 2 + ColonPos - 1;
  Inc(Q);
  while (Q <= Length(T)) and
        ((T[Q] = ' ') or (T[Q] = #9) or (T[Q] = #13) or (T[Q] = #10)) do
    Inc(Q);
  if (Q > Length(T)) or (T[Q] <> '"') then
    Exit;

  Inc(Q);
  Start := Q;
  while Q <= Length(T) do
  begin
    if T[Q] = '\' then
      Inc(Q, 2)
    else if T[Q] = '"' then
      Break
    else
      Inc(Q);
  end;
  if Q > Length(T) then
    Exit;

  Value := JsonUnescape(Copy(T, Start, Q - Start));
  P := Q + 1;
  Result := True;
end;

procedure TInstallBackup.ImportLegacyJson(const FileName: UnicodeString);
var
  Data: RawByteString;
  T, V: UnicodeString;
  P, R, N: Integer;
  Entry: TShortcutBackup;
begin
  if not ReadFileBytesW(FileName, 4 * 1024 * 1024, Data) then
    Exit;
  T := UTF8ToW(Data);
  if TrimW(T) = '' then
    Exit;

  R := Pos('"runKey"', T);
  if R = 0 then
    R := Length(T) + 1;

  P := 1;
  while P < R do
  begin
    Entry.Path := '';
    Entry.Target := '';
    Entry.Args := '';
    Entry.WorkDir := '';
    if not JsonReadStringAt(T, P, 'path', Entry.Path) then
      Break;
    if P > R then
      Break;
    JsonReadStringAt(T, P, 'target', Entry.Target);
    JsonReadStringAt(T, P, 'args', Entry.Args);
    JsonReadStringAt(T, P, 'workdir', Entry.WorkDir);
    if Entry.Path = '' then
      Break;
    N := Length(Shortcuts);
    SetLength(Shortcuts, N + 1);
    Shortcuts[N] := Entry;
  end;

  P := Pos('"existed"', T);
  if P > 0 then
  begin
    V := Copy(T, P, 48);
    RunExisted := Pos('true', V) > 0;
  end;

  P := R;
  if JsonReadStringAt(T, P, 'value', V) then
    RunValue := V;
  if RunExisted then
    RunName := 'Sunbird';
end;

function TInstallBackup.HasShortcut(const Path: UnicodeString): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Shortcuts) do
    if EqualIW(Shortcuts[I].Path, Path) then
      Exit(True);
  Result := False;
end;

{ ------------------------------------------------------------------------- }
{ registry                                                                  }
{ ------------------------------------------------------------------------- }

{ The registry is accessed through the raw API in PhoenixPaths, which keeps
  values as UTF-16 and avoids the UTF-8 round trip of TRegistry. }

function ReadRunValue(const Name: UnicodeString; out Value: UnicodeString): Boolean;
begin
  Result := ReadRegStringW(RUN_KEY, Name, Value);
end;

function WriteRunValue(const Name, Value: UnicodeString): Boolean;
begin
  Result := WriteRegStringW(RUN_KEY, Name, Value);
end;

{ ------------------------------------------------------------------------- }
{ shortcuts                                                                 }
{ ------------------------------------------------------------------------- }

{ Recursive *.lnk scan with plain Win32 calls, so the installer does not need
  the Lazarus FileUtil unit. }
function FindCloseW(hFindFile: THandle): BOOL;
  stdcall; external 'kernel32.dll' name 'FindClose';

procedure CollectLinks(const Dir: UnicodeString; var List: TStringArrayW); forward;

procedure AddLink(const Path: UnicodeString; var List: TStringArrayW);
var
  I, N: Integer;
begin
  for I := 0 to High(List) do
    if EqualIW(List[I], Path) then
      Exit;
  N := Length(List);
  SetLength(List, N + 1);
  List[N] := Path;
end;

procedure CollectLinks(const Dir: UnicodeString; var List: TStringArrayW);
var
  FD: TWin32FindDataW;
  H: THandle;
  Name, Sub, Mask: UnicodeString;
begin
  Mask := PathJoinW(Dir, '*.lnk');
  H := FindFirstFileW(PW(Mask), FD);
  if H <> INVALID_HANDLE_VALUE then
  try
    repeat
      Name := BufferToW(@FD.cFileName[0], MAX_PATH);
      if (Name <> '') and (Name <> '.') and (Name <> '..') then
        AddLink(PathJoinW(Dir, Name), List);
    until not FindNextFileW(H, FD);
  finally
    FindCloseW(H);
  end;

  Mask := PathJoinW(Dir, '*');
  H := FindFirstFileW(PW(Mask), FD);
  if H <> INVALID_HANDLE_VALUE then
  try
    repeat
      Name := BufferToW(@FD.cFileName[0], MAX_PATH);
      if ((FD.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY) <> 0) and
         (Name <> '') and (Name <> '.') and (Name <> '..') then
      begin
        Sub := PathJoinW(Dir, Name);
        CollectLinks(Sub, List);
      end;
    until not FindNextFileW(H, FD);
  finally
    FindCloseW(H);
  end;
end;

function ListShortcutFiles: TStringArrayW;
var
  Roots: array[0..3] of UnicodeString;
  I: Integer;
begin
  SetLength(Result, 0);
  Roots[0] := PathJoinW(GetUserProfileW, 'Desktop');
  Roots[1] := PathJoinW(GetPublicW, 'Desktop');
  Roots[2] := PathJoinW(GetAppDataW,
    'Microsoft\Windows\Start Menu\Programs');
  { Pinned taskbar shortcuts are plain .lnk files here and were previously
    missed, so a pinned Sunbird icon kept bypassing the launcher. }
  Roots[3] := PathJoinW(GetAppDataW,
    'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar');

  for I := 0 to 3 do
  begin
    if (Roots[I] = '') or (not DirExistsW(Roots[I])) then
      Continue;
    CollectLinks(Roots[I], Result);
  end;
end;

{ --- COM ------------------------------------------------------------------ }

var
  GComReady: Boolean = False;

procedure EnsureCom;
begin
  { The LCL application normally does this already; calling it again is
    harmless.  The apartment is never released, which is fine for a process
    that ends right after installing. }
  if not GComReady then
  begin
    OleInitialize(nil);
    GComReady := True;
  end;
end;

{ FPC's ActiveX unit does not export this GUID under the Delphi name. }
const
  IID_IPersistFile_Drover: TGUID = (D1: $0000010B; D2: $0000; D3: $0000;
    D4: ($C0, $00, $00, $00, $00, $00, $00, $46));

function LoadShellLink(const FileName: UnicodeString; out SL: IShellLinkW;
  out PF: IPersistFile): Boolean;
begin
  EnsureCom;
  Result := False;
  SL := nil;
  PF := nil;
  if Failed(CoCreateInstance(CLSID_ShellLink, nil, CLSCTX_INPROC_SERVER,
    IID_IShellLinkW, SL)) then
    Exit;
  if Failed(SL.QueryInterface(IID_IPersistFile_Drover, PF)) then
    Exit;
  Result := Succeeded(PF.Load(PW(FileName), STGM_READ));
end;

function RetargetShortcuts(const LauncherPath, InstallDir, AppDir: UnicodeString;
  Backup: TInstallBackup; out Errors: UnicodeString): Boolean;
var
  Files: TStringArrayW;
  I: Integer;
  SL: IShellLinkW;
  PF: IPersistFile;
  TargetBuf, ArgsBuf, WorkBuf, IconBuf: array[0..1023] of WideChar;
  FD: TWin32FindDataW;
  Target, Args, WorkDir, Icon: UnicodeString;
  Entry: TShortcutBackup;
  IconIndex: Integer;
begin
  Result := True;
  Errors := '';
  Files := ListShortcutFiles;

  for I := 0 to High(Files) do
  begin
    if not LoadShellLink(Files[I], SL, PF) then
      Continue;

    FillChar(TargetBuf, SizeOf(TargetBuf), 0);
    FillChar(FD, SizeOf(FD), 0);
    if Failed(SL.GetPath(@TargetBuf[0], 1024, @FD, SLGP_RAWPATH)) then
      Continue;
    Target := BufferToW(@TargetBuf[0], 1024);
    { Phoenix shortcuts: Sunbird shortcuts, shortcuts pointing straight at
      the Phoenix runtime inside the app folder (that is how they look when
      Sunbird is not involved), plus shortcuts that a previous install of
      this fork already retargeted into our own folder. }
    if not (EqualIW(ExtractFileNameW(Target), 'sunbird.exe') or
            EqualIW(DirOfW(Target), InstallDir) or
            ((AppDir <> '') and StartsWithIW(Target, AddSlashW(AppDir)))) then
      Continue;

    FillChar(ArgsBuf, SizeOf(ArgsBuf), 0);
    SL.GetArguments(@ArgsBuf[0], 1024);
    Args := BufferToW(@ArgsBuf[0], 1024);
    if Pos('--no-runtime', LowerW(Args)) > 0 then
      Continue;

    if EqualIW(Target, LauncherPath) then
      Continue;

    if not Backup.HasShortcut(Files[I]) then
    begin
      FillChar(WorkBuf, SizeOf(WorkBuf), 0);
      SL.GetWorkingDirectory(@WorkBuf[0], 1024);
      WorkDir := BufferToW(@WorkBuf[0], 1024);

      FillChar(IconBuf, SizeOf(IconBuf), 0);
      IconIndex := 0;
      SL.GetIconLocation(@IconBuf[0], 1024, @IconIndex);
      Icon := BufferToW(@IconBuf[0], 1024);

      Entry.Path := Files[I];
      Entry.Target := Target;
      Entry.Args := Args;
      Entry.WorkDir := WorkDir;
      SetLength(Backup.Shortcuts, Length(Backup.Shortcuts) + 1);
      Backup.Shortcuts[High(Backup.Shortcuts)] := Entry;
    end;

    SL.SetPath(PW(LauncherPath));
    SL.SetArguments(PW(''));
    SL.SetWorkingDirectory(PW(InstallDir));
    SL.SetDescription(PW('Discord Phoenix with Phoenix Drover'));
    if Failed(PF.Save(PW(Files[I]), True)) then
    begin
      Errors := Errors + Files[I] + #13#10;
      Result := False;
    end;
  end;
end;

procedure RestoreShortcuts(Backup: TInstallBackup; out Errors: UnicodeString);
var
  I: Integer;
  SL: IShellLinkW;
  PF: IPersistFile;
begin
  Errors := '';
  for I := 0 to High(Backup.Shortcuts) do
  begin
    if not FileExistsW(Backup.Shortcuts[I].Path) then
      Continue;
    if not LoadShellLink(Backup.Shortcuts[I].Path, SL, PF) then
      Continue;
    SL.SetPath(PW(Backup.Shortcuts[I].Target));
    SL.SetArguments(PW(Backup.Shortcuts[I].Args));
    SL.SetWorkingDirectory(PW(Backup.Shortcuts[I].WorkDir));
    if Failed(PF.Save(PW(Backup.Shortcuts[I].Path), True)) then
      Errors := Errors + Backup.Shortcuts[I].Path + #13#10;
  end;
end;

{ ------------------------------------------------------------------------- }
{ autostart                                                                 }
{ ------------------------------------------------------------------------- }

function UpdateAutostart(const LauncherPath: UnicodeString;
  Backup: TInstallBackup): Boolean;
var
  Current, NewValue: UnicodeString;
begin
  Result := True;
  if not ReadRunValue('Sunbird', Current) then
    Exit;
  if not Backup.RunExisted then
  begin
    Backup.RunExisted := True;
    Backup.RunName := 'Sunbird';
    Backup.RunValue := Current;
  end;
  NewValue := '"' + LauncherPath + '" --quiet';
  Result := WriteRunValue('Sunbird', NewValue);
end;

procedure RestoreAutostart(Backup: TInstallBackup);
begin
  if Backup.RunExisted then
    WriteRunValue(Backup.RunName, Backup.RunValue);
end;

{ ------------------------------------------------------------------------- }
{ install / uninstall                                                       }
{ ------------------------------------------------------------------------- }

function GetInstallDir: UnicodeString;
begin
  Result := PathJoinW(GetLocalAppDataW, INSTALL_FOLDER_NAME);
end;

function GetInstalledIniPath: UnicodeString;
begin
  Result := PathJoinW(GetInstallDir, OPTIONS_FILENAME);
end;

function InstallDroverPhoenix(const SourceDir: UnicodeString;
  const Opt: TDroverOptions; out ErrText: UnicodeString): Boolean;
var
  InstallDir, LauncherSrc, LauncherDst, DllSrc, DllDst: UnicodeString;
  PacketSrc, PacketDst, IniPath, BackupPath: UnicodeString;
  Backup: TInstallBackup;
  Errors: UnicodeString;
  PhoenixInfo: TPhoenixInstall;
begin
  Result := False;
  ErrText := '';
  InstallDir := GetInstallDir;
  if not EnsureDirW(InstallDir) then
  begin
    ErrText := 'Cannot create ' + InstallDir + '.';
    Exit;
  end;

  DllSrc := PathJoinW(SourceDir, DLL_FILENAME);
  DllDst := PathJoinW(InstallDir, DLL_FILENAME);
  LauncherSrc := PathJoinW(SourceDir, LAUNCHER_FILENAME);
  LauncherDst := PathJoinW(InstallDir, LAUNCHER_FILENAME);

  if not FileExistsW(DllSrc) then
  begin
    ErrText := DLL_FILENAME + ' was not found next to drover.exe.';
    Exit;
  end;
  if not FileExistsW(LauncherSrc) then
  begin
    ErrText := LAUNCHER_FILENAME + ' was not found next to drover.exe.';
    Exit;
  end;

  if (not EqualIW(DllSrc, DllDst)) and
     (not CopyFileW(PW(DllSrc), PW(DllDst), False)) then
  begin
    ErrText := 'Cannot copy ' + DllDst + ' (error ' +
      IntToStr(GetLastError) + ').';
    Exit;
  end;
  if (not EqualIW(LauncherSrc, LauncherDst)) and
     (not CopyFileW(PW(LauncherSrc), PW(LauncherDst), False)) then
  begin
    ErrText := 'Cannot copy ' + LauncherDst + ' (error ' +
      IntToStr(GetLastError) + ').';
    Exit;
  end;

  PacketSrc := PathJoinW(SourceDir, PACKET_FILENAME);
  PacketDst := PathJoinW(InstallDir, PACKET_FILENAME);
  if FileExistsW(PacketSrc) and (not EqualIW(PacketSrc, PacketDst)) then
    CopyFileW(PW(PacketSrc), PW(PacketDst), False);

  IniPath := PathJoinW(InstallDir, OPTIONS_FILENAME);
  if not SaveOptions(AnsiString(WToUTF8(IniPath)), Opt) then
  begin
    ErrText := 'Cannot write ' + IniPath + '.';
    Exit;
  end;

  BackupPath := PathJoinW(InstallDir, BACKUP_FILENAME);
  Backup := TInstallBackup.Create;
  try
    Backup.Load(BackupPath);
    if (Length(Backup.Shortcuts) = 0) and (not Backup.RunExisted) then
      Backup.ImportLegacyJson(PathJoinW(InstallDir, 'drover-backup.json'));

    if not FindPhoenixInstall(PhoenixInfo) then
      PhoenixInfo.AppDir := '';
    if not RetargetShortcuts(LauncherDst, InstallDir, PhoenixInfo.AppDir,
      Backup, Errors) then
    begin
      Backup.Save(BackupPath);
      ErrText := 'Some shortcuts could not be updated:'#13#10 + Errors;
      Exit;
    end;
    if not UpdateAutostart(LauncherDst, Backup) then
    begin
      Backup.Save(BackupPath);
      ErrText := 'The Sunbird autostart entry could not be updated.';
      Exit;
    end;
    Backup.Save(BackupPath);
  finally
    Backup.Free;
  end;

  Result := True;
end;

function UninstallDroverPhoenix(out ErrText: UnicodeString): Boolean;
var
  InstallDir, BackupPath: UnicodeString;
  Backup: TInstallBackup;
  Errors: UnicodeString;
  Names: array[0..11] of string;
  I: Integer;
  Path: UnicodeString;
begin
  Result := True;
  ErrText := '';
  InstallDir := GetInstallDir;
  BackupPath := PathJoinW(InstallDir, BACKUP_FILENAME);

  Backup := TInstallBackup.Create;
  try
    Backup.Load(BackupPath);
    if (Length(Backup.Shortcuts) = 0) and (not Backup.RunExisted) then
      Backup.ImportLegacyJson(PathJoinW(InstallDir, 'drover-backup.json'));
    RestoreShortcuts(Backup, Errors);
    if Errors <> '' then
    begin
      Result := False;
      ErrText := 'Some shortcuts could not be restored:'#13#10 + Errors;
    end;
    RestoreAutostart(Backup);
  finally
    Backup.Free;
  end;

  Names[0] := LAUNCHER_FILENAME;
  Names[1] := DLL_FILENAME;
  Names[2] := OPTIONS_FILENAME;
  Names[3] := PACKET_FILENAME;
  Names[4] := BACKUP_FILENAME;
  Names[5] := 'drover.log';
  Names[6] := 'drover-launcher.log';
  { Leftovers from the earlier C build, if any. }
  Names[7] := 'drover-phoenix.dll';
  Names[8] := 'drover-phoenix.exe';
  Names[9] := 'drover-phoenix.log';
  Names[10] := 'drover-phoenix-launcher.log';
  Names[11] := 'drover-backup.json';
  for I := 0 to High(Names) do
  begin
    if Names[I] = '' then
      Continue;
    Path := PathJoinW(InstallDir, UnicodeString(Names[I]));
    if FileExistsW(Path) and (not DeleteFileW(PW(Path))) then
    begin
      Result := False;
      ErrText := ErrText + 'Cannot delete ' + Path + #13#10;
    end;
  end;
  RemoveDirectoryW(PW(InstallDir));
end;

end.

{ ---------------------------------------------------------------------------
  LauncherCore

  Starts Discord Phoenix with the proxy flag and injects the drover payload.
  Used by drover-launcher.dpr (the program the shortcuts point at after the
  installer has run).
  --------------------------------------------------------------------------- }

unit LauncherCore;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, Options, DiscordFolders, PhoenixPaths, PhoenixProcess,
  DroverLog;

function RunLauncher(const ProxyUrl, SunbirdOverride, ExeOverride: UnicodeString;
  TimeoutSec: Integer; NoInject, Restart, Quiet: Boolean;
  out ErrText: UnicodeString): Integer;

function BuildProxyUrl(const Raw: UnicodeString): UnicodeString;
procedure WatchPhoenix(const DllPath: UnicodeString);

implementation

const
  PersistentWatcherIntervalMs = 1000;
  PersistentWatcherSettleMs = 4000;
  PersistentWatcherRetryMs = 5000;
  { Phoenix needs a few seconds to finish loading its modules before the
    payload can be injected safely.  Finding the runtime must leave room for
    this settle wait inside the discovery timeout. }
  RuntimeSettleMs = 4000;
  { Extra time granted once the runtime has been seen, so the settle wait
    still fits even when Sunbird used most of the timeout to self-update. }
  RuntimeFoundGraceMs = 10000;

procedure WatchPhoenix(const DllPath: UnicodeString);
var
  Guard: THandle;
  Procs: TProcessInfoArray;
  PID, LastPID: DWORD;
  RetryAt, LastSeenTick: QWord;
  Attempted: Boolean;
  Err: UnicodeString;
  I, Attempts: Integer;
begin
  Guard := CreateMutexW(nil, True, PW('Local\PhoenixDrover-PersistentWatch'));
  if Guard = 0 then
    Exit;
  try
    if GetLastError = ERROR_ALREADY_EXISTS then
      Exit;

    LogText('persistent Phoenix watcher started');
    PID := 0;
    LastPID := 0;
    RetryAt := 0;
    LastSeenTick := 0;
    Attempted := False;
    Attempts := 0;

    while True do
    begin
      PID := 0;
      Procs := EnumProcesses;
      for I := 0 to High(Procs) do
        if IsPhoenixRuntimeName(Procs[I].Name) and
           IsPhoenixPath(Procs[I].Path) then
        begin
          PID := Procs[I].PID;
          Break;
        end;

      if PID <> LastPID then
      begin
        LastPID := PID;
        LastSeenTick := GetTickCount64;
        RetryAt := GetTickCount64 + PersistentWatcherSettleMs;
        Attempted := False;
        Attempts := 0;
      end;

      if (PID <> 0) and (not Attempted) and
         (GetTickCount64 >= RetryAt) then
      begin
        if AlreadyInjected(PID, DLL_FILENAME) then
          Attempted := True
        else
        begin
          if InjectDll(PID, DllPath, Err) then
          begin
            Attempted := True;
            LogFmt('persistent watcher loaded Drover in pid %d', [PID]);
          end
          else
          begin
            LogText(Err);
            Inc(Attempts);
            RetryAt := GetTickCount64 + PersistentWatcherRetryMs;
          end;
        end;
      end;

      { Keep LastSeenTick live so the loop records meaningful runtime churn.
        PID changes and missing PIDs reset the normal retry state above. }
      if (PID <> 0) and (GetTickCount64 - LastSeenTick > 1000) then
        LastSeenTick := GetTickCount64;

      Sleep(PersistentWatcherIntervalMs);
    end;
  finally
    CloseHandle(Guard);
  end;
end;

function BuildProxyUrl(const Raw: UnicodeString): UnicodeString;
var
  V: UnicodeString;
begin
  V := TrimW(Raw);
  if V = '' then
    Exit('');
  if Pos('://', V) = 0 then
    Exit('http://' + V);
  if (Length(V) >= 8) and EqualIW(Copy(V, 1, 8), 'https://') then
    Exit('http://' + Copy(V, 9, MaxInt));
  Result := V;
end;

function Spawn(const Exe, Args, WorkDir: UnicodeString; Flags: DWORD;
  out PI: TProcessInformation; out ErrText: UnicodeString): Boolean;
var
  CmdLine: UnicodeString;
  SI: TStartupInfoW;
begin
  Result := False;
  ErrText := '';
  CmdLine := '"' + Exe + '"' + Args;
  UniqueString(CmdLine);
  FillChar(SI, SizeOf(SI), 0);
  SI.cb := SizeOf(TStartupInfoW);
  FillChar(PI, SizeOf(PI), 0);
  if not CreateProcessW(PW(Exe), PW(CmdLine), nil, nil, False, Flags,
    nil, PW(WorkDir), SI, PI) then
    ErrText := 'Cannot start ' + Exe + ' (error ' +
      IntToStr(GetLastError) + ').'
  else
    Result := True;
end;

function RunLauncher(const ProxyUrl, SunbirdOverride, ExeOverride: UnicodeString;
  TimeoutSec: Integer; NoInject, Restart, Quiet: Boolean;
  out ErrText: UnicodeString): Integer;
var
  Info: TPhoenixInstall;
  RuntimePath, Proxy, Args, Candidate, TargetExe, WorkDir, Err: UnicodeString;
  ExeDir: UnicodeString;
  UseSunbird: Boolean;
  Procs: TProcessInfoArray;
  Before: TPidArray;
  MediaPids: TPidArray;
  MediaSeen: array of QWord;
  I, J, K: Integer;
  RuntimeSeenPid: DWORD;
  RuntimeFoundTick: QWord;
  Running, HasPayload: Boolean;
  Answer: Integer;
  PI: TProcessInformation;
  Flags: DWORD;
  Deadline, MediaDeadline: QWord;
  RuntimePID: DWORD;
begin
  ErrText := '';
  if not FindPhoenixInstall(Info) then
  begin
    ErrText := 'Discord Phoenix was not found.'#13#10#13#10 +
      'Expected %LOCALAPPDATA%\DiscordPhoenix\app or a phoenix-* folder ' +
      'inside a Discord installation.';
    Exit(2);
  end;
  LogFmt('phoenix app: %s', [AnsiString(WToUTF8(Info.AppDir))]);
  LogFmt('runtime exe: %s', [AnsiString(WToUTF8(Info.Runtime))]);

  ExeDir := DirOfW(ModuleFileNameW(0));
  RuntimePath := PathJoinW(Info.AppDir, Info.Runtime);

  { Already running? }
  Running := False;
  HasPayload := False;
  Procs := EnumProcesses;
  for I := 0 to High(Procs) do
    if IsPhoenixRuntimeName(Procs[I].Name) and
       IsPhoenixPath(Procs[I].Path) then
    begin
      Running := True;
      if AlreadyInjected(Procs[I].PID, DLL_FILENAME) then
        HasPayload := True;
    end;

  if Running then
  begin
    if HasPayload and (not Restart) then
    begin
      LogFmt('Phoenix already running with drover.dll; nothing to do', []);
      Exit(0);
    end;
    if not Restart then
    begin
      if Quiet then
      begin
        LogFmt('Phoenix already running without the payload; use --restart', []);
        Exit(0);
      end;
      Answer := MessageBoxW(0,
        PW('Discord Phoenix is already running.'#13#10#13#10 +
           'Restart it to apply the proxy and voice settings?'),
        PW('Phoenix Drover'), MB_YESNO or MB_ICONQUESTION);
      if Answer <> IDYES then
        Exit(0);
    end;
    TerminatePhoenix(Info);
    Sleep(700);
  end;

  Proxy := BuildProxyUrl(ProxyUrl);
  Args := '';
  if Proxy <> '' then
  begin
    Args := ' --proxy-server=' + Proxy;
    LogFmt('proxy: %s', [AnsiString(WToUTF8(MaskCredentialsW(Proxy)))]);
  end
  else
    LogFmt('proxy: direct mode', []);

  { Use Sunbird so that updates and the normal launch chain keep working. }
  UseSunbird := False;
  if ExeOverride <> '' then
  begin
    TargetExe := ExeOverride;
    LogFmt('starting executable given on the command line', []);
  end
  else
  begin
    Candidate := SunbirdOverride;
    if Candidate = '' then
      Candidate := Info.Sunbird;
    if (Candidate <> '') and FileExistsW(Candidate) and
       (not EqualIW(Candidate, RuntimePath)) then
    begin
      TargetExe := Candidate;
      UseSunbird := True;
      LogFmt('starting Sunbird launcher', []);
    end
    else
    begin
      TargetExe := RuntimePath;
      LogFmt('starting Phoenix runtime directly', []);
    end;
  end;

  WorkDir := DirOfW(TargetExe);
  Before := SnapshotRuntimePids;

  Flags := 0;

  if not Spawn(TargetExe, Args, WorkDir, Flags, PI, ErrText) then
    Exit(3);
  LogFmt('started pid %d: %s',
    [PI.dwProcessId, AnsiString(WToUTF8(TargetExe))]);

  CloseHandle(PI.hThread);
  CloseHandle(PI.hProcess);

  if NoInject then
    Exit(0);

  { With Sunbird, watch for the runtime it spawns; started directly, the
    watch finds the process just spawned.  Either way, injection waits for
    startup to settle (see the runtime branch below), so no Sunbird is
    required for the payload to be injected. }
  Deadline := GetTickCount64 + QWord(TimeoutSec) * 1000;
  MediaDeadline := 0;
  RuntimePID := 0;
  RuntimeSeenPid := 0;
  RuntimeFoundTick := 0;
  SetLength(MediaPids, 0);
  SetLength(MediaSeen, 0);

  while GetTickCount64 < Deadline do
  begin
    Procs := EnumProcesses;
    for I := 0 to High(Procs) do
    begin
      if (Procs[I].PID = 0) or PidInList(Before, Procs[I].PID) then
        Continue;

      if (RuntimePID = 0) and IsPhoenixRuntimeName(Procs[I].Name) and
         IsPhoenixPath(Procs[I].Path) then
      begin
        { The payload is an FPC DLL: letting its runtime initialise under
          the loader lock while Phoenix is still loading its own modules
          can deadlock the startup.  Wait a few seconds for the runtime
          to settle before injecting. }
        if RuntimeSeenPid <> Procs[I].PID then
        begin
          RuntimeSeenPid := Procs[I].PID;
          RuntimeFoundTick := GetTickCount64;
          LogFmt('found new Phoenix runtime pid %d', [Procs[I].PID]);
          { Sunbird can spend almost the whole timeout self-updating before
            it spawns the runtime (observed on 2026-12-18: the runtime
            appeared 30 s after launch, at the default deadline).  Extend
            the deadline so the settle wait below still runs and the
            payload is injected instead of exiting with "runtime did not
            appear" while Phoenix starts uninjected. }
          if Deadline < RuntimeFoundTick + RuntimeSettleMs + RuntimeFoundGraceMs then
            Deadline := RuntimeFoundTick + RuntimeSettleMs + RuntimeFoundGraceMs;
        end;
        if GetTickCount64 - RuntimeFoundTick >= RuntimeSettleMs then
        begin
          if InjectDll(Procs[I].PID, PathJoinW(ExeDir, DLL_FILENAME),
            Err) then
          begin
            RuntimePID := Procs[I].PID;
            MediaDeadline := GetTickCount64 + 12000;
          end
          else
          begin
            LogText(Err);
            RuntimePID := DWORD(-1);
            MediaDeadline := GetTickCount64 + 12000;
          end;
        end;
      end
      else if (RuntimePID <> 0) and (RuntimePID <> DWORD(-1)) and
              EqualIW(Procs[I].Name, 'discord_media.exe') and
              StartsWithIW(Procs[I].Path, AddSlashW(Info.AppDir)) then
      begin
        { Same settling delay as for the runtime (see above). }
        J := -1;
        for K := 0 to High(MediaPids) do
          if MediaPids[K] = Procs[I].PID then
          begin
            J := K;
            Break;
          end;
        if J < 0 then
        begin
          J := Length(MediaPids);
          SetLength(MediaPids, J + 1);
          SetLength(MediaSeen, J + 1);
          MediaPids[J] := Procs[I].PID;
          MediaSeen[J] := GetTickCount64;
          LogFmt('found discord_media.exe pid %d', [Procs[I].PID]);
        end
        else if (MediaSeen[J] <> 0) and
                (GetTickCount64 - MediaSeen[J] >= 3000) then
        begin
          MediaSeen[J] := 0;    { attempted; do not retry in a tight loop }
          if not AlreadyInjected(Procs[I].PID, DLL_FILENAME) then
          begin
            if not InjectDll(Procs[I].PID, PathJoinW(ExeDir, DLL_FILENAME),
              Err) then
              LogText(Err);
          end;
        end;
      end;
    end;

    if (RuntimePID <> 0) and (MediaDeadline <> 0) and
       (GetTickCount64 > MediaDeadline) then
      Break;
    Sleep(50);
  end;

  if RuntimePID = 0 then
  begin
    ErrText := 'Sunbird was started, but the Discord Phoenix runtime did ' +
      'not appear within ' + IntToStr(TimeoutSec) + ' seconds.'#13#10#13#10 +
      'Sunbird may be updating; start again when the update is done.';
    Exit(5);
  end;
  if RuntimePID = DWORD(-1) then
    Exit(4);
  Result := 0;
end;

end.

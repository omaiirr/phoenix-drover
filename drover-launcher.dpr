{ ---------------------------------------------------------------------------
  drover-launcher

  The program the Discord Phoenix shortcuts point at after installation.

  It reads drover.ini (or the command line), starts Sunbird with the Chromium
  style --proxy-server flag and injects drover.dll into the Phoenix runtime.

  Usage:
    drover-launcher.exe [--proxy URL] [--no-proxy] [--restart] [--quiet]
                        [--sunbird PATH] [--exe PATH] [--timeout SECONDS]
                        [--watch] [--no-inject] [--help]
  --------------------------------------------------------------------------- }

program drover_launcher;

{$mode delphi}{$H+}
{$APPTYPE GUI}
{ Application icon (red PD logo; see appicon.rc / drover.ico). }
{$R appicon.res}

uses
  Windows, SysUtils, PhoenixPaths, DroverLog, LauncherCore, Options;

function CommandLineToArgvW(lpCmdLine: LPCWSTR;
  var pNumArgs: Integer): PPWideChar; stdcall; external 'shell32.dll';

function ArgCountAndList(out Args: TStringArrayW): Integer;
var
  P: PPWideChar;
  N, I: Integer;
begin
  Args := nil;
  N := 0;
  P := CommandLineToArgvW(GetCommandLineW, N);
  if P = nil then
  begin
    Result := 0;
    Exit;
  end;
  try
    SetLength(Args, N);
    for I := 0 to N - 1 do
      Args[I] := UnicodeString(P[I]);
  finally
    LocalFree(HLOCAL(P));
  end;
  Result := N;
end;

procedure ShowUsage;
begin
  MessageBoxW(0,
    PW('drover-launcher.exe - Phoenix Drover'#13#10#13#10 +
       'Usage:'#13#10 +
       '  drover-launcher.exe [options]'#13#10#13#10 +
       'Options:'#13#10 +
       '  --proxy URL       Proxy (overrides drover.ini)'#13#10 +
       '  --no-proxy        Direct mode: no proxy, UDP bypass only'#13#10 +
       '  --restart         Close a running Phoenix instance first'#13#10 +
       '  --timeout SEC     Seconds to wait for the runtime (default 120)'#13#10 +
       '  --sunbird PATH    Use a specific Sunbird launcher'#13#10 +
       '  --exe PATH        Start a specific Phoenix executable'#13#10 +
       '  --no-inject       Only apply the proxy, skip the UDP payload'#13#10 +
       '  --quiet           No message boxes'#13#10 +
       '  --watch           Stay resident and hook every Phoenix relaunch'#13#10 +
       '  --help            This text'#13#10#13#10 +
       'The proxy is read from drover.ini next to this program:'#13#10 +
       '  [drover]'#13#10 +
       '  proxy = socks5://user:pass@127.0.0.1:1080'),
    PW('Phoenix Drover'), MB_OK or MB_ICONINFORMATION);
end;

var
  Args: TStringArrayW;
  Argc, I, TimeoutSec, Rc: Integer;
  ExeDir, ProxyOverride, Sunbird, Exe, Proxy, ErrText: UnicodeString;
  NoProxy, NoInject, Restart, Quiet, Watch: Boolean;
begin
  Argc := ArgCountAndList(Args);
  ExeDir := DirOfW(ModuleFileNameW(0));
  LogInit(PathJoinW(ExeDir, 'drover-launcher.log'));
  LogFmt('=== drover-launcher started ===', []);

  ProxyOverride := '';
  Sunbird := '';
  Exe := '';
  { Sunbird self-updates can take tens of seconds before the Phoenix
    runtime is spawned; 30 s was not enough and made the first launch after
    every Sunbird update fail while Phoenix came up uninjected. }
  TimeoutSec := 120;
  NoProxy := False;
  NoInject := False;
  Restart := False;
  Quiet := False;
  Watch := False;

  I := 1;
  while I < Argc do
  begin
    if EqualIW(Args[I], '--help') or EqualIW(Args[I], '--?') then
    begin
      ShowUsage;
      ExitCode := 0;
      Exit;
    end
    else if EqualIW(Args[I], '--proxy') and (I + 1 < Argc) then
    begin
      Inc(I);
      ProxyOverride := Args[I];
    end
    else if StartsWithIW(Args[I], '--proxy=') then
      ProxyOverride := Copy(Args[I], 9, MaxInt)
    else if EqualIW(Args[I], '--no-proxy') then
      NoProxy := True
    else if EqualIW(Args[I], '--no-inject') then
      NoInject := True
    else if EqualIW(Args[I], '--restart') then
      Restart := True
    else if EqualIW(Args[I], '--quiet') then
      Quiet := True
    else if EqualIW(Args[I], '--watch') then
      Watch := True
    else if EqualIW(Args[I], '--timeout') and (I + 1 < Argc) then
    begin
      Inc(I);
      TimeoutSec := StrToIntDef(string(Args[I]), 120);
      if TimeoutSec <= 0 then
        TimeoutSec := 120;
    end
    else if EqualIW(Args[I], '--sunbird') and (I + 1 < Argc) then
    begin
      Inc(I);
      Sunbird := Args[I];
    end
    else if EqualIW(Args[I], '--exe') and (I + 1 < Argc) then
    begin
      Inc(I);
      Exe := Args[I];
    end;
    Inc(I);
  end;

  if not FileExistsW(PathJoinW(ExeDir, DLL_FILENAME)) then
  begin
    ErrText := DLL_FILENAME + ' is missing.'#13#10#13#10 +
      'Keep drover-launcher.exe and drover.dll in the same folder.';
    LogText(ErrText);
    if not Quiet then
      MessageBoxW(0, PW(ErrText), PW('Phoenix Drover'),
        MB_OK or MB_ICONERROR);
    ExitCode := 1;
    Exit;
  end;

  Proxy := '';
  if not NoProxy then
  begin
    if ProxyOverride <> '' then
      Proxy := ProxyOverride
    else
      Proxy := GetIniProxyW(PathJoinW(ExeDir, OPTIONS_FILENAME));
    if not LooksLikeProxyW(Proxy) then
      Proxy := '';
  end;

  Rc := RunLauncher(Proxy, Sunbird, Exe, TimeoutSec, NoInject, Restart,
    Quiet, ErrText);
  if (Rc <> 0) and (ErrText <> '') then
  begin
    LogText(ErrText);
    if not Quiet then
      MessageBoxW(0, PW(ErrText), PW('Phoenix Drover'),
        MB_OK or MB_ICONERROR);
  end
  else if Rc = 0 then
    LogFmt('done (rc=0)', []);

  if (Rc = 0) and Watch and (not NoInject) then
  begin
    WatchPhoenix(PathJoinW(ExeDir, DLL_FILENAME));
    Exit;
  end;

  ExitCode := Rc;
end.

{ ---------------------------------------------------------------------------
  PhoenixProcess

  Process helpers for Discord Phoenix: enumeration, DLL injection and clean
  shutdown.  Shared by the launcher and the installer.
  --------------------------------------------------------------------------- }

unit PhoenixProcess;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, PhoenixPaths, DiscordFolders;

const
  TH32CS_SNAPPROCESS = $00000002;
  TH32CS_SNAPMODULE = $00000008;
  TH32CS_SNAPMODULE32 = $00000010;
  PROCESS_QUERY_LIMITED_INFORMATION = $1000;

type
  TProcessEntry32W = record
    dwSize: DWORD;
    cntUsage: DWORD;
    th32ProcessID: DWORD;
    th32DefaultHeapID: ULONG_PTR;
    th32ModuleID: DWORD;
    cntThreads: DWORD;
    th32ParentProcessID: DWORD;
    pcPriClassBase: LongInt;
    dwFlags: DWORD;
    szExeFile: array[0..MAX_PATH - 1] of WideChar;
  end;

  TModuleEntry32W = record
    dwSize: DWORD;
    th32ModuleID: DWORD;
    th32ProcessID: DWORD;
    GlblcntUsage: DWORD;
    ProccntUsage: DWORD;
    modBaseAddr: PByte;
    modBaseSize: DWORD;
    hModule: HMODULE;
    szModule: array[0..255] of WideChar;
    szExePath: array[0..MAX_PATH - 1] of WideChar;
  end;

  TProcessInfo = record
    PID: DWORD;
    Name: UnicodeString;
    Path: UnicodeString;
  end;
  TProcessInfoArray = array of TProcessInfo;
  TPidArray = array of DWORD;

function EnumProcesses: TProcessInfoArray;
function QueryProcessPath(PID: DWORD): UnicodeString;
function AlreadyInjected(PID: DWORD; const DllName: UnicodeString): Boolean;
function InjectDll(PID: DWORD; const DllPath: UnicodeString;
  out ErrText: UnicodeString): Boolean;
function IsPhoenixRunning: Boolean;
function SnapshotRuntimePids: TPidArray;
function PidInList(const List: TPidArray; PID: DWORD): Boolean;
procedure TerminatePhoenix(const Info: TPhoenixInstall);

implementation

function CreateToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): THandle;
  stdcall; external 'kernel32.dll';
function Process32FirstW(hSnapshot: THandle; var lppe: TProcessEntry32W): BOOL;
  stdcall; external 'kernel32.dll';
function Process32NextW(hSnapshot: THandle; var lppe: TProcessEntry32W): BOOL;
  stdcall; external 'kernel32.dll';
function Module32FirstW(hSnapshot: THandle; var lpme: TModuleEntry32W): BOOL;
  stdcall; external 'kernel32.dll';
function Module32NextW(hSnapshot: THandle; var lpme: TModuleEntry32W): BOOL;
  stdcall; external 'kernel32.dll';
function QueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD;
  lpExeName: LPWSTR; var lpdwSize: DWORD): BOOL; stdcall; external 'kernel32.dll';

function QueryProcessPath(PID: DWORD): UnicodeString;
var
  H: THandle;
  Buf: array of WideChar;
  Size: DWORD;
begin
  Result := '';
  H := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, PID);
  if H = 0 then
    Exit;
  try
    Size := 32768;
    SetLength(Buf, Size);
    if QueryFullProcessImageNameW(H, 0, @Buf[0], Size) then
      Result := BufferToW(@Buf[0], Size);
  finally
    CloseHandle(H);
  end;
end;

function EnumProcesses: TProcessInfoArray;
var
  Snap: THandle;
  PE: TProcessEntry32W;
  P: TProcessInfo;
  N: Integer;
begin
  SetLength(Result, 0);
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if Snap = INVALID_HANDLE_VALUE then
    Exit;
  try
    FillChar(PE, SizeOf(PE), 0);
    PE.dwSize := SizeOf(PE);
    if Process32FirstW(Snap, PE) then
      repeat
        if PE.th32ProcessID <> 0 then
        begin
          P.PID := PE.th32ProcessID;
          P.Name := BufferToW(@PE.szExeFile[0], MAX_PATH);
          P.Path := QueryProcessPath(P.PID);
          N := Length(Result);
          SetLength(Result, N + 1);
          Result[N] := P;
        end;
      until not Process32NextW(Snap, PE);
  finally
    CloseHandle(Snap);
  end;
end;

function AlreadyInjected(PID: DWORD; const DllName: UnicodeString): Boolean;
var
  Snap: THandle;
  ME: TModuleEntry32W;
begin
  Result := False;
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPMODULE or TH32CS_SNAPMODULE32,
    PID);
  if Snap = INVALID_HANDLE_VALUE then
    Exit;
  try
    FillChar(ME, SizeOf(ME), 0);
    ME.dwSize := SizeOf(ME);
    if Module32FirstW(Snap, ME) then
      repeat
        if EqualIW(BufferToW(@ME.szModule[0], 256), DllName) then
          Exit(True);
      until not Module32NextW(Snap, ME);
  finally
    CloseHandle(Snap);
  end;
end;

function InjectDll(PID: DWORD; const DllPath: UnicodeString;
  out ErrText: UnicodeString): Boolean;
var
  H: THandle;
  Remote: Pointer;
  Bytes: NativeUInt;
  K32: HMODULE;
  LoadLib: TFNThreadStartRoutine;
  Th: THandle;
  ExitCode, TID, WaitRes: DWORD;
  WowTarget, WowSelf: BOOL;
  FreeRemote: Boolean;
  DllName: UnicodeString;
begin
  Result := False;
  ErrText := '';
  ExitCode := 0;
  FreeRemote := False;
  DllName := ExtractFileNameW(DllPath);

  if AlreadyInjected(PID, DllName) then
    Exit(True);

  H := OpenProcess(PROCESS_CREATE_THREAD or PROCESS_QUERY_INFORMATION or
    PROCESS_VM_OPERATION or PROCESS_VM_WRITE, False, PID);
  if H = 0 then
  begin
    ErrText := 'Cannot open the Phoenix process (pid ' + IntToStr(PID) +
      ', error ' + IntToStr(GetLastError) + ').';
    Exit;
  end;

  try
    WowTarget := False;
    WowSelf := False;
    IsWow64Process(H, @WowTarget);
    IsWow64Process(GetCurrentProcess, @WowSelf);
    if WowTarget <> WowSelf then
    begin
      if WowTarget then
        ErrText := 'Phoenix is 32-bit but this tool is 64-bit.'
      else
        ErrText := 'Phoenix is 64-bit but this tool is 32-bit.';
      Exit;
    end;

    Bytes := (Length(DllPath) + 1) * SizeOf(WideChar);
    Remote := VirtualAllocEx(H, nil, Bytes, MEM_COMMIT or MEM_RESERVE,
      PAGE_READWRITE);
    if Remote = nil then
    begin
      ErrText := 'VirtualAllocEx failed (error ' + IntToStr(GetLastError) +
        ').';
      Exit;
    end;

    try
      if not WriteProcessMemory(H, Remote, PW(DllPath), Bytes, nil) then
      begin
        ErrText := 'WriteProcessMemory failed (error ' +
          IntToStr(GetLastError) + ').';
        Exit;
      end;

      K32 := GetModuleHandleW(PW('kernel32.dll'));
      if K32 = 0 then
        K32 := LoadLibraryW(PW('kernel32.dll'));
      if K32 = 0 then
      begin
        ErrText := 'kernel32.dll was not found.';
        Exit;
      end;
      LoadLib := TFNThreadStartRoutine(GetProcAddress(K32, 'LoadLibraryW'));
      if not Assigned(LoadLib) then
      begin
        ErrText := 'LoadLibraryW was not found.';
        Exit;
      end;

      FreeRemote := True;
      TID := 0;
      Th := CreateRemoteThread(H, nil, 0, LoadLib, Remote, 0, TID);
      if Th = 0 then
      begin
        ErrText := 'CreateRemoteThread failed (error ' +
          IntToStr(GetLastError) + ').';
        Exit;
      end;
      try
        WaitRes := WaitForSingleObject(Th, 60000);
        if WaitRes = WAIT_TIMEOUT then
        begin
          { The remote thread is still blocked (usually on the loader lock
            while the target is starting).  It may read the path buffer
            later, so leak those few bytes instead of freeing under it. }
          FreeRemote := False;
          ErrText := 'LoadLibraryW did not return within 60 seconds ' +
            'in pid ' + IntToStr(PID) + '.';
          Exit;
        end;
        ExitCode := 0;
        GetExitCodeThread(Th, ExitCode);
      finally
        CloseHandle(Th);
      end;
    finally
      if FreeRemote then
        VirtualFreeEx(H, Remote, 0, MEM_RELEASE);
    end;

    Sleep(150);
    Result := AlreadyInjected(PID, DllName);
    if not Result then
      ErrText := 'LoadLibraryW returned ' + IntToHex(ExitCode, 8) +
        ' in pid ' + IntToStr(PID) + '.';
  finally
    CloseHandle(H);
  end;
end;

function IsPhoenixRunning: Boolean;
var
  Procs: TProcessInfoArray;
  I: Integer;
begin
  Procs := EnumProcesses;
  for I := 0 to High(Procs) do
    if IsPhoenixRuntimeName(Procs[I].Name) and
       IsPhoenixPath(Procs[I].Path) then
      Exit(True);
  Result := False;
end;

function SnapshotRuntimePids: TPidArray;
var
  Procs: TProcessInfoArray;
  I, N: Integer;
begin
  SetLength(Result, 0);
  Procs := EnumProcesses;
  for I := 0 to High(Procs) do
    if IsPhoenixRuntimeName(Procs[I].Name) and
       IsPhoenixPath(Procs[I].Path) then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := Procs[I].PID;
    end;
end;

function PidInList(const List: TPidArray; PID: DWORD): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(List) do
    if List[I] = PID then
      Exit(True);
  Result := False;
end;

procedure TerminatePhoenix(const Info: TPhoenixInstall);
var
  Procs: TProcessInfoArray;
  I, Pass, Killed: Integer;
  H: THandle;
  IsMine: Boolean;
begin
  Killed := 0;
  for Pass := 0 to 5 do
  begin
    Procs := EnumProcesses;
    for I := 0 to High(Procs) do
    begin
      if (Procs[I].PID = 0) or (Procs[I].PID = GetCurrentProcessId) then
        Continue;
      IsMine := False;
      { Everything that lives in the Phoenix app folder belongs to the client:
        the runtime, discord_media.exe, the crash handler, ... }
      if (Info.AppDir <> '') and
         StartsWithIW(Procs[I].Path, AddSlashW(Info.AppDir)) then
        IsMine := True
      else if EqualIW(Procs[I].Name, Info.Runtime) and
              IsPhoenixPath(Procs[I].Path) then
        IsMine := True;
      if not IsMine then
        Continue;
      H := OpenProcess(PROCESS_TERMINATE, False, Procs[I].PID);
      if H <> 0 then
      begin
        if TerminateProcess(H, 0) then
          Inc(Killed);
        CloseHandle(H);
      end;
    end;
    Sleep(250);
  end;
end;

end.

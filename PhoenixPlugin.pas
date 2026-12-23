{ ---------------------------------------------------------------------------
  PhoenixPlugin

  The injected payload.  Phoenix binaries are linked with
  /DEPENDENTLOADFLAG:0x800 (LOAD_LIBRARY_SEARCH_SYSTEM32), so the classic
  version.dll side-loading used by Drover cannot work.  The launcher injects
  this DLL instead.

  It reproduces Drover's UDP voice trick:

    on the first outgoing 74 byte datagram of a socket:
      send drover-packet.bin (if present)
      send one 0x00 byte
      send one 0x01 byte
      Sleep(50)
      let the real datagram go out

  The TCP proxy is not handled here.  Phoenix understands Chromium's
  --proxy-server flag natively, so the launcher simply passes it to Sunbird.

  Hooks are installed by patching the ws2_32 import table of the Phoenix
  modules.  Only modules inside the Phoenix installation are touched; patching
  system DLLs is unnecessary and destabilises the process.

  Important: the hooked send functions can run on voice threads with only a
  few KB of stack left.  They must not log, read files or allocate big stack
  frames.  File I/O and logging happen on the dedicated UDP worker thread.
  --------------------------------------------------------------------------- }

unit PhoenixPlugin;

{$mode delphi}{$H+}

interface

procedure DroverAttach;
procedure PhoenixInitialize;

implementation

uses
  Windows, SysUtils, PhoenixNet, PhoenixPaths, DroverLog, Options;

const
  MAX_PACKET_SIZE = 1 shl 20;
  MAX_VOICE_SOCKETS = 4096;
  UDP_WORKER_WAIT_MS = 2000;
  MAX_UDP_SLOTS = 16;

  TH32CS_SNAPMODULE = $00000008;
  TH32CS_SNAPMODULE32 = $00000010;

  GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS = $00000004;
  GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT = $00000002;

  IMAGE_DIRECTORY_ENTRY_IMPORT = 1;

type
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

  TImageThunkData = record
    case Integer of
      0: (ForwarderString: PByte);
      1: (Function_: NativeUInt);
      2: (Ordinal: DWORD);
      3: (AddressOfData: PByte);
  end;
  PImageThunkData = ^TImageThunkData;

  TImageImportDescriptor = record
    OriginalFirstThunk: DWORD;
    TimeDateStamp: DWORD;
    ForwarderChain: DWORD;
    Name: DWORD;
    FirstThunk: DWORD;
  end;
  PImageImportDescriptor = ^TImageImportDescriptor;

  TImageImportByName = record
    Hint: Word;
    Name: array[0..0] of AnsiChar;
  end;
  PImageImportByName = ^TImageImportByName;

  TUdpRequest = record
    Sock: TDroverSocket;
    HasTo: Boolean;
    ToLen: Integer;
    ToAddr: TDroverSockAddrStorage;
  end;

  { A voice socket is identified by handle plus its local endpoint. Handles
    alone are reused by Winsock, so handle-only tracking can mistake a new
    rotated socket for an already-rewritten one. }
  TVoiceSocket = record
    Sock: TDroverSocket;
    AddrLen: Integer;
    Addr: TDroverSockAddrStorage;
  end;

  TUdpSlot = record
    Req: TUdpRequest;
    Done: THandle;
    InUse: Boolean;
    Queued: Boolean;
    Seq: DWORD;
  end;

function HookWSASendMsg(Sock: TDroverSocket; Msg: PDroverWSAMsg;
  Flags: DWORD; Sent: PDWORD; Ov: PDroverWSAOverlapped;
  Cr: Pointer): Integer; stdcall; forward;
function HookWSASendTo(Sock: TDroverSocket; Bufs: PDroverWSABuf;
  Count: DWORD; Sent: PDWORD; Flags: DWORD; ToAddr: PDroverSockAddr;
  ToLen: Integer; Ov: PDroverWSAOverlapped; Cr: Pointer): Integer;
  stdcall; forward;
function HookWSASend(Sock: TDroverSocket; Bufs: PDroverWSABuf;
  Count: DWORD; Sent: PDWORD; Flags: DWORD; Ov: PDroverWSAOverlapped;
  Cr: Pointer): Integer; stdcall; forward;
function HookSendTo(Sock: TDroverSocket; Buf: PAnsiChar;
  Len, Flags: Integer; ToAddr: PDroverSockAddr;
  ToLen: Integer): Integer; stdcall; forward;
function HookSend(Sock: TDroverSocket; Buf: PAnsiChar;
  Len, Flags: Integer): Integer; stdcall; forward;
function HookCloseSocket(Sock: TDroverSocket): Integer; stdcall; forward;

var
  GSelf: HMODULE = 0;
  GDllDir: UnicodeString = '';
  GAppDir: UnicodeString = '';
  GConfigPath: UnicodeString = '';
  GPacketPath: UnicodeString = '';

  GUdpSlotLock: CRITICAL_SECTION;
  GUdpSockLock: CRITICAL_SECTION;
  GUdpQueueSem: THandle = 0;
  GUdpWorker: THandle = 0;
  GUdpSlots: array[0..MAX_UDP_SLOTS - 1] of TUdpSlot;
  GUdpNextSeq: DWORD = 0;
  GVoiceSockets: array[0..MAX_VOICE_SOCKETS - 1] of TVoiceSocket;
  GVoiceSocketCount: Integer = 0;

function CreateToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): THandle;
  stdcall; external 'kernel32.dll';
function Module32FirstW(hSnapshot: THandle; var lpme: TModuleEntry32W): BOOL;
  stdcall; external 'kernel32.dll';
function Module32NextW(hSnapshot: THandle; var lpme: TModuleEntry32W): BOOL;
  stdcall; external 'kernel32.dll';
function GetModuleHandleExW(dwFlags: DWORD; lpModuleName: PWideChar;
  var hModule: HMODULE): BOOL; stdcall; external 'kernel32.dll';

function AnsiLower(C: AnsiChar): AnsiChar;
begin
  if (C >= 'A') and (C <= 'Z') then
    Result := AnsiChar(Ord(C) + 32)
  else
    Result := C;
end;

function AnsiEqualI(A, B: PAnsiChar): Boolean;
begin
  while (A^ <> #0) and (B^ <> #0) do
  begin
    if AnsiLower(A^) <> AnsiLower(B^) then
      Exit(False);
    Inc(A);
    Inc(B);
  end;
  Result := (A^ = #0) and (B^ = #0);
end;

{ ------------------------------------------------------------------------- }
{ IAT patching                                                              }
{ ------------------------------------------------------------------------- }

function IatFindSlot(ModBase: HMODULE; const DllName, FuncName: AnsiString):
  PPointer;
var
  Base: PByte;
  Nt: PByte;
  Opt, DirOff, ImpRva: DWORD;
  Imp: PImageImportDescriptor;
  IatBase, InttBase: PByte;
  Ibn: PImageImportByName;
  I: NativeUInt;
begin
  Result := nil;
  if (ModBase = 0) or (ModBase = GSelf) then
    Exit;

  Base := PByte(ModBase);
  if PWord(Base)^ <> $5A4D then               { IMAGE_DOS_SIGNATURE 'MZ' }
    Exit;
  Nt := Base + PLongInt(Base + $3C)^;
  if PDWORD(Nt)^ <> $00004550 then            { IMAGE_NT_SIGNATURE }
    Exit;

  Opt := 24;                                  { optional header offset }
  if PWord(Nt + Opt)^ = $020B then            { PE32+ }
    DirOff := Opt + 112
  else
    DirOff := Opt + 96;

  ImpRva := PDWORD(Nt + DirOff +
    IMAGE_DIRECTORY_ENTRY_IMPORT * SizeOf(DWORD) * 2)^;
  if ImpRva = 0 then
    Exit;

  Imp := PImageImportDescriptor(Base + ImpRva);
  while Imp^.Name <> 0 do
  begin
    if AnsiEqualI(PAnsiChar(Base + Imp^.Name), PAnsiChar(DllName)) then
    begin
      { Explicit byte arithmetic: indexing a pointer-to-array is not
        portable between Delphi and FPC. }
      IatBase := Base + Imp^.FirstThunk;
      if Imp^.OriginalFirstThunk <> 0 then
        InttBase := Base + Imp^.OriginalFirstThunk
      else
        InttBase := IatBase;

      I := 0;
      while PPointer(IatBase + I * SizeOf(Pointer))^ <> nil do
      begin
        if (NativeUInt(PPointer(InttBase + I * SizeOf(Pointer))^) and
            IMAGE_ORDINAL_FLAG64) = 0 then
        begin
          Ibn := PImageImportByName(Base +
            NativeUInt(PPointer(InttBase + I * SizeOf(Pointer))^));
          if AnsiEqualI(@Ibn^.Name[0], PAnsiChar(FuncName)) then
            Exit(PPointer(IatBase + I * SizeOf(Pointer)));
        end;
        Inc(I);
      end;
    end;
    Inc(Imp);
  end;
end;

function PatchIat(ModBase: HMODULE; const DllName, FuncName: AnsiString;
  Replacement: Pointer): Boolean;
var
  Slot: PPointer;
  OldProtect, Tmp: DWORD;
begin
  Result := False;
  Slot := IatFindSlot(ModBase, DllName, FuncName);
  if Slot = nil then
    Exit;
  if Slot^ = Replacement then
    Exit;
  OldProtect := 0;
  if not VirtualProtect(Pointer(Slot), SizeOf(Pointer), PAGE_READWRITE,
    @OldProtect) then
    Exit;
  Slot^ := Replacement;
  VirtualProtect(Pointer(Slot), SizeOf(Pointer), OldProtect, @Tmp);
  Result := True;
end;

procedure PatchModule(ModBase: HMODULE; const ModName: UnicodeString);
var
  N: Integer;
begin
  N := 0;
  if Assigned(RealWSASendMsg) and
     PatchIat(ModBase, 'ws2_32.dll', 'WSASendMsg',
       Pointer(@HookWSASendMsg)) then Inc(N);
  if Assigned(RealWSASendTo) and
     PatchIat(ModBase, 'ws2_32.dll', 'WSASendTo',
       Pointer(@HookWSASendTo)) then Inc(N);
  if Assigned(RealWSASend) and
     PatchIat(ModBase, 'ws2_32.dll', 'WSASend',
       Pointer(@HookWSASend)) then Inc(N);
  if Assigned(RealSendTo) and
     PatchIat(ModBase, 'ws2_32.dll', 'sendto',
       Pointer(@HookSendTo)) then Inc(N);
  if Assigned(RealSend) and
     PatchIat(ModBase, 'ws2_32.dll', 'send',
       Pointer(@HookSend)) then Inc(N);
  if Assigned(RealCloseSocket) and
     PatchIat(ModBase, 'ws2_32.dll', 'closesocket',
       Pointer(@HookCloseSocket)) then Inc(N);
  if N > 0 then
    LogFmt('hooked %d ws2_32 import(s) in %s',
      [N, AnsiString(WToUTF8(ModName))]);
end;

function IsAppModule(ModBase: HMODULE): Boolean;
var
  Path: array[0..511] of WideChar;
  N: DWORD;
begin
  if GAppDir = '' then
    Exit(False);
  N := GetModuleFileNameW(ModBase, @Path[0], 512);
  Result := (N > 0) and (N < 512) and
            StartsWithIW(BufferToW(@Path[0], N), GAppDir);
end;

procedure PatchAllModules;
var
  Snap: THandle;
  Me: TModuleEntry32W;
begin
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPMODULE or
    TH32CS_SNAPMODULE32, GetCurrentProcessId);
  if Snap = INVALID_HANDLE_VALUE then
    Exit;
  try
    FillChar(Me, SizeOf(Me), 0);
    Me.dwSize := SizeOf(Me);
    if Module32FirstW(Snap, Me) then
      repeat
        if Me.hModule = GSelf then
          Continue;
        if not IsAppModule(Me.hModule) then
          Continue;
        PatchModule(Me.hModule, BufferToW(@Me.szModule[0], 256));
      until not Module32NextW(Snap, Me);
  finally
    CloseHandle(Snap);
  end;
end;

{ Patch only the late-loaded voice module. GetModuleHandleExW with flags=0
  takes a temporary reference, preventing unload while its IAT is inspected. }
procedure PatchLateMediaModule;
var
  ModuleHandle: HMODULE;
  ModuleName: UnicodeString;
begin
  ModuleName := 'discord_media_core.dll';
  ModuleHandle := 0;
  if not GetModuleHandleExW(0, PW(ModuleName), ModuleHandle) then
    Exit;
  try
    if IsAppModule(ModuleHandle) then
      PatchModule(ModuleHandle, ModuleName);
  finally
    FreeLibrary(ModuleHandle);
  end;
end;

function LateMediaWatcherThread(Param: Pointer): DWORD; stdcall;
begin
  while True do
  begin
    PatchLateMediaModule;
    Sleep(1000);
  end;
  Result := 0;
end;

{ ------------------------------------------------------------------------- }
{ UDP worker                                                                }
{ ------------------------------------------------------------------------- }

procedure RemoveVoiceSocket(Sock: TDroverSocket);
var
  I, J: Integer;
begin
  EnterCriticalSection(GUdpSockLock);
  try
    I := 0;
    while I < GVoiceSocketCount do
    begin
      if GVoiceSockets[I].Sock = Sock then
      begin
        for J := I to GVoiceSocketCount - 2 do
          GVoiceSockets[J] := GVoiceSockets[J + 1];
        Dec(GVoiceSocketCount);
      end
      else
        Inc(I);
    end;
  finally
    LeaveCriticalSection(GUdpSockLock);
  end;
end;

function UdpWorker(Param: Pointer): DWORD; stdcall;
var
  Req: TUdpRequest;
  Packet: RawByteString;
  Size: DWORD;
  Zero, One: Byte;
  SockType, SockTypeLen, I, J, SlotIndex, FoundIndex: Integer;
  Seen: Boolean;
  BestSeq: DWORD;
  SlotDone: THandle;
  LocalAddr: TDroverSockAddrStorage;
  LocalLen, CmpLen: Integer;
  AddrMatch: Boolean;
begin
  while True do
  begin
    if WaitForSingleObject(GUdpQueueSem, INFINITE) <> WAIT_OBJECT_0 then
      Break;

    SlotIndex := -1;
    SlotDone := 0;
    EnterCriticalSection(GUdpSlotLock);
    try
      BestSeq := 0;
      for I := 0 to High(GUdpSlots) do
        if GUdpSlots[I].Queued and
           ((SlotIndex < 0) or (GUdpSlots[I].Seq < BestSeq)) then
        begin
          SlotIndex := I;
          BestSeq := GUdpSlots[I].Seq;
        end;
      if SlotIndex >= 0 then
      begin
        GUdpSlots[SlotIndex].Queued := False;
        Req := GUdpSlots[SlotIndex].Req;
        SlotDone := GUdpSlots[SlotIndex].Done;
      end;
    finally
      LeaveCriticalSection(GUdpSlotLock);
    end;
    if SlotIndex < 0 then
      Continue;

    { Winsock inspection and socket tracking stay on this worker.  Phoenix's
      media send threads can have very little stack, so the hooks only queue
      a fixed-size request and wait. }
    SockType := 0;
    SockTypeLen := SizeOf(SockType);
    if (not Assigned(RealGetSockOpt)) or
       (RealGetSockOpt(Req.Sock, SOL_SOCKET, SO_TYPE,
         PAnsiChar(@SockType), @SockTypeLen) <> 0) or
       (SockType <> SOCK_DGRAM) then
    begin
      SetEvent(SlotDone);
      Continue;
    end;
    { Identify the socket by handle and local endpoint. A recycled handle
      with a new local port is a new socket and must be rewritten again. }
    FillChar(LocalAddr, SizeOf(LocalAddr), 0);
    LocalLen := 0;
    if Assigned(RealGetSockName) then
    begin
      LocalLen := SizeOf(LocalAddr);
      if RealGetSockName(Req.Sock, @LocalAddr, @LocalLen) <> 0 then
        LocalLen := 0
      else if LocalLen > SizeOf(LocalAddr) then
        LocalLen := SizeOf(LocalAddr);
    end;

    Seen := False;
    EnterCriticalSection(GUdpSockLock);
    try
      FoundIndex := -1;
      for I := 0 to GVoiceSocketCount - 1 do
        if GVoiceSockets[I].Sock = Req.Sock then
        begin
          FoundIndex := I;
          if (LocalLen = 0) or (GVoiceSockets[I].AddrLen = 0) then
            Seen := True
          else if GVoiceSockets[I].AddrLen = LocalLen then
          begin
            AddrMatch := True;
            CmpLen := LocalLen;
            for J := 0 to CmpLen - 1 do
              if PByte(NativeUInt(@GVoiceSockets[FoundIndex].Addr) + NativeUInt(J))^ <>
                 PByte(NativeUInt(@LocalAddr) + NativeUInt(J))^ then
              begin
                AddrMatch := False;
                Break;
              end;
            Seen := AddrMatch;
          end;
          Break;
        end;

      if not Seen then
      begin
        if FoundIndex >= 0 then
        begin
          GVoiceSockets[FoundIndex].AddrLen := LocalLen;
          GVoiceSockets[FoundIndex].Addr := LocalAddr;
        end
        else if GVoiceSocketCount < MAX_VOICE_SOCKETS then
        begin
          GVoiceSockets[GVoiceSocketCount].Sock := Req.Sock;
          GVoiceSockets[GVoiceSocketCount].AddrLen := LocalLen;
          GVoiceSockets[GVoiceSocketCount].Addr := LocalAddr;
          Inc(GVoiceSocketCount);
        end;
      end;
    finally
      LeaveCriticalSection(GUdpSockLock);
    end;

    if Seen then
    begin
      SetEvent(SlotDone);
      Continue;
    end;

    { The destination can only be replayed through sendto(); if some other
      entry point produced it, fall back to the connected send. }
    if Req.HasTo and (not Assigned(RealSendTo)) then
      Req.HasTo := False;
    if (not Req.HasTo) and (not Assigned(RealSend)) then
    begin
      SetEvent(SlotDone);
      Continue;
    end;

    Size := 0;
    Packet := '';
    if ReadFileBytesW(GPacketPath, MAX_PACKET_SIZE, Packet) then
      Size := Length(Packet);

    if Size > 0 then
    begin
      if Req.HasTo then
        RealSendTo(Req.Sock, PAnsiChar(Pointer(Packet)), Size, 0,
          PDroverSockAddr(@Req.ToAddr), Req.ToLen)
      else
        RealSend(Req.Sock, PAnsiChar(Pointer(Packet)), Size, 0);
    end;

    Zero := 0;
    One := 1;
    if Req.HasTo then
    begin
      RealSendTo(Req.Sock, PAnsiChar(@Zero), 1, 0,
        PDroverSockAddr(@Req.ToAddr), Req.ToLen);
      RealSendTo(Req.Sock, PAnsiChar(@One), 1, 0,
        PDroverSockAddr(@Req.ToAddr), Req.ToLen);
    end
    else
    begin
      RealSend(Req.Sock, PAnsiChar(@Zero), 1, 0);
      RealSend(Req.Sock, PAnsiChar(@One), 1, 0);
    end;

    LogFmt('udp: first 74-byte datagram on socket %d, sent %d byte packet + 2 bytes',
      [Int64(Req.Sock), Size]);
    Sleep(50);
    SetEvent(SlotDone);
  end;
  Result := 0;
end;

{ Called from hooked send functions. Queue one request per caller so a busy
  worker cannot permanently drop a socket's single first-datagram rewrite.
  Keep the frame tiny: only slot bookkeeping happens on this thread. }
procedure MaybeRewriteUdp(Sock: TDroverSocket;
  ToAddr: PDroverSockAddr; ToLen: Integer);
var
  I, SlotIndex: Integer;
  WaitRes: DWORD;
begin
  if GUdpWorker = 0 then
    Exit;

  SlotIndex := -1;
  EnterCriticalSection(GUdpSlotLock);
  try
    for I := 0 to High(GUdpSlots) do
      if not GUdpSlots[I].InUse then
      begin
        SlotIndex := I;
        GUdpSlots[I].InUse := True;
        GUdpSlots[I].Queued := True;
        Inc(GUdpNextSeq);
        GUdpSlots[I].Seq := GUdpNextSeq;
        GUdpSlots[I].Req.Sock := Sock;
        GUdpSlots[I].Req.HasTo := (ToAddr <> nil) and (ToLen > 0) and
          (ToLen <= SizeOf(GUdpSlots[I].Req.ToAddr));
        if GUdpSlots[I].Req.HasTo then
        begin
          Move(ToAddr^, GUdpSlots[I].Req.ToAddr, ToLen);
          GUdpSlots[I].Req.ToLen := ToLen;
        end
        else
          GUdpSlots[I].Req.ToLen := 0;
        Break;
      end;
  finally
    LeaveCriticalSection(GUdpSlotLock);
  end;

  if SlotIndex < 0 then
    Exit;

  ReleaseSemaphore(GUdpQueueSem, 1, nil);
  WaitRes := WaitForSingleObject(GUdpSlots[SlotIndex].Done,
    UDP_WORKER_WAIT_MS);

  EnterCriticalSection(GUdpSlotLock);
  try
    if WaitRes = WAIT_OBJECT_0 then
    begin
      GUdpSlots[SlotIndex].InUse := False;
      GUdpSlots[SlotIndex].Queued := False;
    end;
    { On timeout the worker may still own the slot; leave it marked in use
      rather than letting another caller overwrite the pending request. }
  finally
    LeaveCriticalSection(GUdpSlotLock);
  end;
end;

{ ------------------------------------------------------------------------- }
{ hooks                                                                     }
{ ------------------------------------------------------------------------- }

function HookWSASendMsg(Sock: TDroverSocket; Msg: PDroverWSAMsg;
  Flags: DWORD; Sent: PDWORD; Ov: PDroverWSAOverlapped;
  Cr: Pointer): Integer; stdcall;
begin
  if (Msg <> nil) and (Msg^.dwBufferCount = 1) and
     (Msg^.lpBuffers <> nil) and
     (PDroverWSABufArray(Msg^.lpBuffers)^[0].len = 74) then
    MaybeRewriteUdp(Sock, Msg^.name, Msg^.namelen);
  Result := RealWSASendMsg(Sock, Msg, Flags, Sent, Ov, Cr);
end;

function HookWSASendTo(Sock: TDroverSocket; Bufs: PDroverWSABuf;
  Count: DWORD; Sent: PDWORD; Flags: DWORD; ToAddr: PDroverSockAddr;
  ToLen: Integer; Ov: PDroverWSAOverlapped; Cr: Pointer): Integer; stdcall;
begin
  if (Bufs <> nil) and (Count = 1) and
     (PDroverWSABufArray(Bufs)^[0].len = 74) then
    MaybeRewriteUdp(Sock, ToAddr, ToLen);
  Result := RealWSASendTo(Sock, Bufs, Count, Sent, Flags, ToAddr, ToLen,
    Ov, Cr);
end;

function HookWSASend(Sock: TDroverSocket; Bufs: PDroverWSABuf;
  Count: DWORD; Sent: PDWORD; Flags: DWORD; Ov: PDroverWSAOverlapped;
  Cr: Pointer): Integer; stdcall;
begin
  if (Bufs <> nil) and (Count = 1) and
     (PDroverWSABufArray(Bufs)^[0].len = 74) then
    MaybeRewriteUdp(Sock, nil, 0);
  Result := RealWSASend(Sock, Bufs, Count, Sent, Flags, Ov, Cr);
end;

function HookSendTo(Sock: TDroverSocket; Buf: PAnsiChar;
  Len, Flags: Integer; ToAddr: PDroverSockAddr;
  ToLen: Integer): Integer; stdcall;
begin
  if Len = 74 then
    MaybeRewriteUdp(Sock, ToAddr, ToLen);
  Result := RealSendTo(Sock, Buf, Len, Flags, ToAddr, ToLen);
end;

function HookSend(Sock: TDroverSocket; Buf: PAnsiChar;
  Len, Flags: Integer): Integer; stdcall;
begin
  if Len = 74 then
    MaybeRewriteUdp(Sock, nil, 0);
  Result := RealSend(Sock, Buf, Len, Flags);
end;

function HookCloseSocket(Sock: TDroverSocket): Integer; stdcall;
begin
  RemoveVoiceSocket(Sock);
  Result := RealCloseSocket(Sock);
end;

{ ------------------------------------------------------------------------- }
{ configuration                                                             }
{ ------------------------------------------------------------------------- }

procedure PickConfigPath;
var
  Candidate, ExePath: UnicodeString;
begin
  GConfigPath := '';
  Candidate := PathJoinW(GDllDir, OPTIONS_FILENAME);
  if FileExistsW(Candidate) then
    GConfigPath := Candidate
  else
  begin
    ExePath := ModuleFileNameW(0);
    Candidate := PathJoinW(DirOfW(ExePath), OPTIONS_FILENAME);
    if FileExistsW(Candidate) then
      GConfigPath := Candidate;
  end;

  if GConfigPath <> '' then
    GPacketPath := PathJoinW(DirOfW(GConfigPath), PACKET_FILENAME)
  else
    GPacketPath := PathJoinW(GDllDir, PACKET_FILENAME);
end;

procedure ApplyProxyEnv;
var
  Proxy, Url: UnicodeString;
begin
  Proxy := '';
  if GConfigPath <> '' then
    Proxy := GetIniProxyW(GConfigPath);
  if not LooksLikeProxyW(Proxy) then
  begin
    LogFmt('proxy: direct mode', []);
    Exit;
  end;

  Url := Proxy;
  if Pos('://', Url) = 0 then
    Url := 'http://' + Url;

  SetEnvironmentVariableW(PW('HTTP_PROXY'), PW(Url));
  SetEnvironmentVariableW(PW('HTTPS_PROXY'), PW(Url));
  SetEnvironmentVariableW(PW('ALL_PROXY'), PW(Url));
  SetEnvironmentVariableW(PW('http_proxy'), PW(Url));
  SetEnvironmentVariableW(PW('https_proxy'), PW(Url));
  SetEnvironmentVariableW(PW('all_proxy'), PW(Url));

  LogFmt('proxy: %s', [AnsiString(WToUTF8(MaskCredentialsW(Url)))]);
end;

{ ------------------------------------------------------------------------- }
{ start                                                                     }
{ ------------------------------------------------------------------------- }

procedure PhoenixInitialize;
var
  SelfPath, ExePath: UnicodeString;
  TID: DWORD;
  WatcherHandle: THandle;
  I: Integer;
  QueueReady: Boolean;
begin
  IsMultiThread := True;

  GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS or
    GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
    LPCWSTR(@PhoenixInitialize), GSelf);
  DisableThreadLibraryCalls(GSelf);

  SelfPath := ModuleFileNameW(GSelf);
  GDllDir := DirOfW(SelfPath);
  LogInit(PathJoinW(GDllDir, 'drover.log'));
  LogFmt('--- drover.dll loaded in pid %d ---', [GetCurrentProcessId]);

  ResolveRealFunctions;

  ExePath := ModuleFileNameW(0);
  GAppDir := AddSlashW(DirOfW(ExePath));

  InitializeCriticalSection(GUdpSlotLock);
  InitializeCriticalSection(GUdpSockLock);

  PickConfigPath;
  ApplyProxyEnv;

  GUdpQueueSem := CreateSemaphoreW(nil, 0, MAX_UDP_SLOTS, nil);
  QueueReady := GUdpQueueSem <> 0;
  for I := 0 to High(GUdpSlots) do
  begin
    GUdpSlots[I].Done := CreateEventW(nil, False, False, nil);
    GUdpSlots[I].InUse := False;
    GUdpSlots[I].Queued := False;
    GUdpSlots[I].Seq := 0;
    if GUdpSlots[I].Done = 0 then
      QueueReady := False;
  end;
  if QueueReady then
  begin
    GUdpWorker := CreateThread(nil, 256 * 1024, @UdpWorker, nil, 0, TID);
    if GUdpWorker = 0 then
      LogFmt('udp worker thread failed (%d)', [GetLastError]);
  end;

  { Patch currently loaded app modules once, then watch only the media core
    by name. Its handle is temporarily referenced while patching, avoiding
    stale bases from broad module snapshots during Phoenix codec churn. }
  PatchAllModules;
  WatcherHandle := CreateThread(nil, 0, @LateMediaWatcherThread, nil, 0, TID);
  if WatcherHandle <> 0 then
    CloseHandle(WatcherHandle)
  else
    LogFmt('late media module watcher thread failed (%d)', [GetLastError]);

  LogFmt('initialisation complete', []);
end;

{ ------------------------------------------------------------------------- }
{ library entry point                                                        }
{ ------------------------------------------------------------------------- }

var
  GAttached: LongInt = 0;

function AttachThread(Param: Pointer): DWORD; stdcall;
begin
  try
    PhoenixInitialize;
  except
    { Never let an exception escape into the loader. }
  end;
  Result := 0;
end;

procedure DroverAttach;
var
  TID: DWORD;
  H: THandle;
begin
  { LoadLibraryW only starts this thread; the hooks are installed there, so
    nothing but thread creation happens under the loader lock. }
  if InterlockedExchange(GAttached, 1) <> 0 then
    Exit;
  IsMultiThread := True;
  H := CreateThread(nil, 256 * 1024, @AttachThread, nil, 0, TID);
  if H <> 0 then
    CloseHandle(H);
end;

end.

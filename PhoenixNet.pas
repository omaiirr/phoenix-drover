{ ---------------------------------------------------------------------------
  PhoenixNet

  Minimal Winsock declarations for the payload.  The real functions are
  resolved at runtime with GetProcAddress so that the DLL does not depend on
  the import table of the injected process.
  --------------------------------------------------------------------------- }

unit PhoenixNet;

{$mode delphi}{$H+}

interface

uses
  Windows;

const
  SO_TYPE = $1008;
  SOL_SOCKET = $FFFF;
  SOCK_DGRAM = 2;
  IMAGE_ORDINAL_FLAG64 = QWord($8000000000000000);

type
  TDroverSocket = NativeUInt;

  TDroverSockAddr = record
    sa_family: Word;
    sa_data: array[0..13] of AnsiChar;
  end;
  PDroverSockAddr = ^TDroverSockAddr;

  TDroverSockAddrStorage = record
    ss_family: Word;
    pad: array[0..125] of Byte;
  end;
  PDroverSockAddrStorage = ^TDroverSockAddrStorage;

  TDroverWSABuf = record
    len: ULONG;
    buf: PAnsiChar;
  end;
  PDroverWSABuf = ^TDroverWSABuf;

  TDroverWSABufArray = array[0..1023] of TDroverWSABuf;
  PDroverWSABufArray = ^TDroverWSABufArray;

  TDroverWSAMsg = record
    name: PDroverSockAddr;
    namelen: Integer;
    lpBuffers: PDroverWSABuf;
    dwBufferCount: ULONG;
    Control: TDroverWSABuf;
    dwFlags: ULONG;
  end;
  PDroverWSAMsg = ^TDroverWSAMsg;

  TDroverWSAOverlapped = record
    Internal: NativeUInt;
    InternalHigh: NativeUInt;
    Offset: DWORD;
    OffsetHigh: DWORD;
    hEvent: THandle;
  end;
  PDroverWSAOverlapped = ^TDroverWSAOverlapped;

  Tfn_send = function(s: TDroverSocket; buf: PAnsiChar;
    len, flags: Integer): Integer; stdcall;
  Tfn_sendto = function(s: TDroverSocket; buf: PAnsiChar;
    len, flags: Integer; to_: PDroverSockAddr;
    tolen: Integer): Integer; stdcall;
  Tfn_wsasend = function(s: TDroverSocket; bufs: PDroverWSABuf;
    count: DWORD; sent: PDWORD; flags: DWORD;
    ov: PDroverWSAOverlapped; cr: Pointer): Integer; stdcall;
  Tfn_wsasendto = function(s: TDroverSocket; bufs: PDroverWSABuf;
    count: DWORD; sent: PDWORD; flags: DWORD;
    to_: PDroverSockAddr; tolen: Integer;
    ov: PDroverWSAOverlapped; cr: Pointer): Integer; stdcall;
  Tfn_wsasendmsg = function(s: TDroverSocket; msg: PDroverWSAMsg;
    flags: DWORD; sent: PDWORD; ov: PDroverWSAOverlapped;
    cr: Pointer): Integer; stdcall;
  Tfn_getsockopt = function(s: TDroverSocket; level, optname: Integer;
    optval: PAnsiChar; optlen: PInteger): Integer; stdcall;
  Tfn_getsockname = function(s: TDroverSocket; name: PDroverSockAddrStorage;
    namelen: PInteger): Integer; stdcall;
  Tfn_closesocket = function(s: TDroverSocket): Integer; stdcall;

var
  RealSend: Tfn_send = nil;
  RealSendTo: Tfn_sendto = nil;
  RealWSASend: Tfn_wsasend = nil;
  RealWSASendTo: Tfn_wsasendto = nil;
  RealWSASendMsg: Tfn_wsasendmsg = nil;
  RealGetSockOpt: Tfn_getsockopt = nil;
  RealGetSockName: Tfn_getsockname = nil;
  RealCloseSocket: Tfn_closesocket = nil;

procedure ResolveRealFunctions;

implementation

procedure ResolveRealFunctions;
var
  Ws2: HMODULE;
  Name: UnicodeString;
begin
  Name := 'ws2_32.dll';
  Ws2 := GetModuleHandleW(PWideChar(Pointer(Name)));
  if Ws2 = 0 then
    Ws2 := LoadLibraryW(PWideChar(Pointer(Name)));
  if Ws2 = 0 then
    Exit;

  RealSend := Tfn_send(GetProcAddress(Ws2, 'send'));
  RealSendTo := Tfn_sendto(GetProcAddress(Ws2, 'sendto'));
  RealWSASend := Tfn_wsasend(GetProcAddress(Ws2, 'WSASend'));
  RealWSASendTo := Tfn_wsasendto(GetProcAddress(Ws2, 'WSASendTo'));
  RealWSASendMsg := Tfn_wsasendmsg(GetProcAddress(Ws2, 'WSASendMsg'));
  RealGetSockOpt := Tfn_getsockopt(GetProcAddress(Ws2, 'getsockopt'));
  RealGetSockName := Tfn_getsockname(GetProcAddress(Ws2, 'getsockname'));
  RealCloseSocket := Tfn_closesocket(GetProcAddress(Ws2, 'closesocket'));
end;

end.

{ ---------------------------------------------------------------------------
  SocketManager

  Forked from Drover's SocketManager.pas.  Drover records a socket when it is
  created; an injected payload starts after the process is already running, so
  the type is looked up lazily with getsockopt(SO_TYPE) on the first datagram.

  The class only remembers "this socket already got the first datagram"
  treatment.  Everything is guarded by a critical section and the caller side
  has a very small stack frame.
  --------------------------------------------------------------------------- }

unit SocketManager;

{$mode delphi}{$H+}

interface

uses
  Windows, PhoenixNet;

const
  MAX_TRACKED_SOCKETS = 4096;

type
  TSocketManagerItem = record
    Sock: TDroverSocket;
    SockType: Integer;          { 0 = unknown, 1 = stream, 2 = datagram }
    FirstDone: Boolean;
  end;

  TSocketManager = class
  private
    FItems: array of TSocketManagerItem;
    FLock: CRITICAL_SECTION;

    function FindIndex(Sock: TDroverSocket): Integer;
    function SockType(Sock: TDroverSocket): Integer;
  public
    constructor Create;
    destructor Destroy; override;

    { Returns True exactly once for the first datagram sent on a socket. }
    function MarkFirstDatagram(Sock: TDroverSocket): Boolean;
  end;

implementation

constructor TSocketManager.Create;
begin
  inherited Create;
  InitializeCriticalSection(FLock);
  SetLength(FItems, 0);
end;

destructor TSocketManager.Destroy;
begin
  DeleteCriticalSection(FLock);
  inherited Destroy;
end;

function TSocketManager.FindIndex(Sock: TDroverSocket): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Sock = Sock then
      Exit(I);
  Result := -1;
end;

function TSocketManager.SockType(Sock: TDroverSocket): Integer;
var
  T, L: Integer;
begin
  Result := 0;
  if not Assigned(RealGetSockOpt) then
    Exit;
  T := 0;
  L := SizeOf(T);
  if RealGetSockOpt(Sock, SOL_SOCKET, SO_TYPE, PAnsiChar(@T), @L) <> 0 then
    Exit;
  if T = SOCK_DGRAM then
    Result := 2
  else
    Result := 1;
end;

function TSocketManager.MarkFirstDatagram(Sock: TDroverSocket): Boolean;
var
  I: Integer;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    I := FindIndex(Sock);
    if I < 0 then
    begin
      if Length(FItems) >= MAX_TRACKED_SOCKETS then
        Exit;
      SetLength(FItems, Length(FItems) + 1);
      I := High(FItems);
      FItems[I].Sock := Sock;
      FItems[I].SockType := SockType(Sock);
      FItems[I].FirstDone := False;
    end;

    if (FItems[I].SockType = 2) and (not FItems[I].FirstDone) then
    begin
      FItems[I].FirstDone := True;
      Result := True;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

end.

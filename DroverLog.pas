{ ---------------------------------------------------------------------------
  DroverLog

  Tiny append-only logger.  It is only called from threads with a normal
  stack (payload initialisation, the UDP worker and the module watcher), never
  from the hooked send() functions.
  --------------------------------------------------------------------------- }

unit DroverLog;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, PhoenixPaths;

procedure LogInit(const Path: UnicodeString);
procedure LogFmt(const Fmt: AnsiString; const Args: array of const);
procedure LogText(const Text: UnicodeString);
procedure LogClose;

implementation

var
  GFile: THandle = INVALID_HANDLE_VALUE;
  GLock: CRITICAL_SECTION;
  GReady: Boolean = False;

procedure LogInit(const Path: UnicodeString);
begin
  if GReady then
    Exit;
  GFile := CreateFileW(PW(Path), FILE_APPEND_DATA,
    FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_ALWAYS,
    FILE_ATTRIBUTE_NORMAL, 0);
  InitializeCriticalSection(GLock);
  GReady := True;
end;

procedure LogFmt(const Fmt: AnsiString; const Args: array of const);
var
  S, Prefix: AnsiString;
  ST: SYSTEMTIME;
  Written: DWORD;
begin
  if (not GReady) or (GFile = INVALID_HANDLE_VALUE) then
    Exit;
  try
    S := Format(Fmt, Args);
  except
    S := Fmt;
  end;
  GetLocalTime(ST);
  Prefix := Format('[%.4d-%.2d-%.2d %.2d:%.2d:%.2d] ',
    [ST.wYear, ST.wMonth, ST.wDay, ST.wHour, ST.wMinute, ST.wSecond]);
  S := Prefix + S + #13#10;
  EnterCriticalSection(GLock);
  try
    WriteFile(GFile, S[1], Length(S), Written, nil);
  finally
    LeaveCriticalSection(GLock);
  end;
end;

procedure LogText(const Text: UnicodeString);
begin
  LogFmt('%s', [AnsiString(WToUTF8(Text))]);
end;

procedure LogClose;
begin
  if not GReady then
    Exit;
  GReady := False;
  if GFile <> INVALID_HANDLE_VALUE then
  begin
    CloseHandle(GFile);
    GFile := INVALID_HANDLE_VALUE;
  end;
  DeleteCriticalSection(GLock);
end;

end.

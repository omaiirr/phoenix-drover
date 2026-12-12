{ ---------------------------------------------------------------------------
  PhoenixPaths

  Small Unicode path / INI helpers used by the launcher, the payload and the
  installer.  Everything is explicit UnicodeString so that paths with non
  ASCII characters survive the trip through the Win32 API.
  --------------------------------------------------------------------------- }

unit PhoenixPaths;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils;

type
  TStringArrayW = array of UnicodeString;

function PW(const S: UnicodeString): PWideChar; inline;
function BufferToW(Buf: PWideChar; MaxLen: Integer): UnicodeString;

function DirOfW(const Path: UnicodeString): UnicodeString;
function AddSlashW(const Path: UnicodeString): UnicodeString;
function PathJoinW(const Dir, Name: UnicodeString): UnicodeString;
function FileExistsW(const Path: UnicodeString): Boolean;
function DirExistsW(const Path: UnicodeString): Boolean;
function EnsureDirW(const Dir: UnicodeString): Boolean;

function ModuleFileNameW(Module: HMODULE): UnicodeString;
function GetEnvW(const Name: UnicodeString): UnicodeString;
function GetLocalAppDataW: UnicodeString;
function GetAppDataW: UnicodeString;
function GetUserProfileW: UnicodeString;
function GetPublicW: UnicodeString;

function ReadFileBytesW(const Path: UnicodeString; MaxSize: DWORD;
  out Data: RawByteString): Boolean;
function WriteFileBytesW(const Path: UnicodeString;
  const Data: RawByteString): Boolean;
function ReadRegStringW(const SubKey, ValueName: UnicodeString;
  out Value: UnicodeString): Boolean;
function WriteRegStringW(const SubKey, ValueName, Value: UnicodeString): Boolean;
function GetIniProxyW(const Path: UnicodeString): UnicodeString;
function LooksLikeProxyW(const Value: UnicodeString): Boolean;
function MaskCredentialsW(const Value: UnicodeString): UnicodeString;

function UTF8ToW(const S: RawByteString): UnicodeString;
function WToUTF8(const S: UnicodeString): RawByteString;

function TrimW(const S: UnicodeString): UnicodeString;
function LowerW(const S: UnicodeString): UnicodeString;
function EqualIW(const A, B: UnicodeString): Boolean;
function StartsWithIW(const S, Prefix: UnicodeString): Boolean;
function ExtractFileNameW(const Path: UnicodeString): UnicodeString;

implementation

var
  GEmptyWide: array[0..1] of WideChar = (#0, #0);

function PW(const S: UnicodeString): PWideChar;
begin
  { An empty FPC UnicodeString has a nil data pointer, but most Win32 APIs
    expect a pointer to an empty (single NUL) string instead. }
  if S = '' then
    Result := @GEmptyWide[0]
  else
    Result := PWideChar(Pointer(S));
end;

function BufferToW(Buf: PWideChar; MaxLen: Integer): UnicodeString;
var
  N: Integer;
begin
  N := 0;
  while (N < MaxLen) and (Buf[N] <> #0) do
    Inc(N);
  SetString(Result, Buf, N);
end;

function DirOfW(const Path: UnicodeString): UnicodeString;
var
  P: Integer;
begin
  P := Length(Path);
  while (P > 0) and ((Path[P] = '\') or (Path[P] = '/')) do
    Dec(P);
  while (P > 0) and (Path[P] <> '\') and (Path[P] <> '/') do
    Dec(P);
  if P = 0 then
    Result := ''
  else
    Result := Copy(Path, 1, P - 1);
end;

function AddSlashW(const Path: UnicodeString): UnicodeString;
begin
  Result := Path;
  if (Result <> '') and (Result[Length(Result)] <> '\') and
     (Result[Length(Result)] <> '/') then
    Result := Result + '\';
end;

function PathJoinW(const Dir, Name: UnicodeString): UnicodeString;
begin
  if Dir = '' then
    Exit(Name);
  Result := AddSlashW(Dir) + Name;
end;

function FileExistsW(const Path: UnicodeString): Boolean;
var
  Attr: DWORD;
begin
  Attr := GetFileAttributesW(PW(Path));
  Result := (Attr <> INVALID_FILE_ATTRIBUTES) and
            ((Attr and FILE_ATTRIBUTE_DIRECTORY) = 0);
end;

function DirExistsW(const Path: UnicodeString): Boolean;
var
  Attr: DWORD;
begin
  Attr := GetFileAttributesW(PW(Path));
  Result := (Attr <> INVALID_FILE_ATTRIBUTES) and
            ((Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0);
end;

function EnsureDirW(const Dir: UnicodeString): Boolean;
var
  Parent: UnicodeString;
begin
  if Dir = '' then
    Exit(False);
  if DirExistsW(Dir) then
    Exit(True);
  Parent := DirOfW(Dir);
  if (Parent <> '') and (Parent <> Dir) then
    EnsureDirW(Parent);
  Result := CreateDirectoryW(PW(Dir), nil) or
            (GetLastError = ERROR_ALREADY_EXISTS);
end;

function ModuleFileNameW(Module: HMODULE): UnicodeString;
var
  Buf: array of WideChar;
  Size, N: DWORD;
begin
  Result := '';
  Size := 1024;
  while Size <= 32768 do
  begin
    SetLength(Buf, Size);
    N := GetModuleFileNameW(Module, @Buf[0], Size);
    if N = 0 then
      Exit('');
    if N < Size then
      Exit(BufferToW(@Buf[0], N));
    Size := Size * 2;
  end;
end;

function GetEnvW(const Name: UnicodeString): UnicodeString;
var
  Buf: array of WideChar;
  Size, N: DWORD;
begin
  Result := '';
  Size := 1024;
  while Size <= 32768 do
  begin
    SetLength(Buf, Size);
    N := GetEnvironmentVariableW(PW(Name), @Buf[0], Size);
    if N = 0 then
      Exit('');
    if N < Size then
      Exit(BufferToW(@Buf[0], N));
    Size := N + 1;
  end;
end;

function GetLocalAppDataW: UnicodeString;
begin
  Result := GetEnvW('LOCALAPPDATA');
end;

function GetAppDataW: UnicodeString;
begin
  Result := GetEnvW('APPDATA');
end;

function GetUserProfileW: UnicodeString;
begin
  Result := GetEnvW('USERPROFILE');
end;

function GetPublicW: UnicodeString;
begin
  Result := GetEnvW('PUBLIC');
end;

function ReadFileBytesW(const Path: UnicodeString; MaxSize: DWORD;
  out Data: RawByteString): Boolean;
var
  H: THandle;
  Size, Read: DWORD;
begin
  Result := False;
  Data := '';
  H := CreateFileW(PW(Path), GENERIC_READ,
    FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING,
    FILE_ATTRIBUTE_NORMAL, 0);
  if H = INVALID_HANDLE_VALUE then
    Exit;
  try
    Size := GetFileSize(H, nil);
    if (Size = DWORD(INVALID_FILE_SIZE)) or (Size > MaxSize) then
      Exit;
    SetLength(Data, Size);
    if Size > 0 then
    begin
      Read := 0;
      if not ReadFile(H, Data[1], Size, Read, nil) then
        Exit;
      if Read <> Size then
        Exit;
    end;
    Result := True;
  finally
    CloseHandle(H);
  end;
end;

function WriteFileBytesW(const Path: UnicodeString;
  const Data: RawByteString): Boolean;
var
  H: THandle;
  Written: DWORD;
begin
  Result := False;
  H := CreateFileW(PW(Path), GENERIC_WRITE, FILE_SHARE_READ, nil,
    CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
  if H = INVALID_HANDLE_VALUE then
    Exit;
  try
    if Length(Data) > 0 then
    begin
      Written := 0;
      if not WriteFile(H, Data[1], DWORD(Length(Data)), Written, nil) then
        Exit;
      if Written <> DWORD(Length(Data)) then
        Exit;
    end;
    Result := True;
  finally
    CloseHandle(H);
  end;
end;

function UTF8ToW(const S: RawByteString): UnicodeString;
begin
  Result := UTF8Decode(S);
end;

function WToUTF8(const S: UnicodeString): RawByteString;
begin
  Result := UTF8Encode(S);
end;

{ --- registry (raw API, values are kept as UTF-16) ------------------------- }

const
  HKCU_KEY: HKEY = HKEY($80000001);
  REG_SZ_C = 1;
  REG_EXPAND_SZ_C = 2;
  KEY_READ_C = $20019;
  KEY_SET_VALUE_C = $0002;

function RegOpenKeyExW_r(hKey: HKEY; lpSubKey: PWideChar; ulOptions,
  samDesired: DWORD; var phkResult: HKEY): LongInt; stdcall;
  external 'advapi32.dll' name 'RegOpenKeyExW';
function RegQueryValueExW_r(hKey: HKEY; lpValueName: PWideChar;
  lpReserved: Pointer; lpType: PDWORD; lpData: Pointer;
  lpcbData: PDWORD): LongInt; stdcall;
  external 'advapi32.dll' name 'RegQueryValueExW';
function RegSetValueExW_r(hKey: HKEY; lpValueName: PWideChar;
  Reserved: DWORD; dwType: DWORD; lpData: Pointer; cbData: DWORD): LongInt;
  stdcall; external 'advapi32.dll' name 'RegSetValueExW';
function RegCloseKey_r(hKey: HKEY): LongInt; stdcall;
  external 'advapi32.dll' name 'RegCloseKey';

function ReadRegStringW(const SubKey, ValueName: UnicodeString;
  out Value: UnicodeString): Boolean;
var
  Key: HKEY;
  Buf: array of WideChar;
  Size, Typ: DWORD;
begin
  Result := False;
  Value := '';
  Key := 0;
  if RegOpenKeyExW_r(HKCU_KEY, PW(SubKey), 0, KEY_READ_C, Key) <> 0 then
    Exit;
  try
    Size := 0;
    Typ := 0;
    if RegQueryValueExW_r(Key, PW(ValueName), nil, @Typ, nil, @Size) <> 0 then
      Exit;
    if (Typ <> REG_SZ_C) and (Typ <> REG_EXPAND_SZ_C) then
      Exit;
    SetLength(Buf, (Size div SizeOf(WideChar)) + 1);
    FillChar(Buf[0], Length(Buf) * SizeOf(WideChar), 0);
    if RegQueryValueExW_r(Key, PW(ValueName), nil, @Typ, @Buf[0], @Size) <> 0 then
      Exit;
    Value := BufferToW(@Buf[0], Length(Buf));
    Result := True;
  finally
    RegCloseKey_r(Key);
  end;
end;

function WriteRegStringW(const SubKey, ValueName, Value: UnicodeString): Boolean;
var
  Key: HKEY;
begin
  Result := False;
  Key := 0;
  if RegOpenKeyExW_r(HKCU_KEY, PW(SubKey), 0, KEY_SET_VALUE_C, Key) <> 0 then
    Exit;
  try
    Result := RegSetValueExW_r(Key, PW(ValueName), 0, REG_SZ_C, PW(Value),
      DWORD((Length(Value) + 1) * SizeOf(WideChar))) = 0;
  finally
    RegCloseKey_r(Key);
  end;
end;

function TrimW(const S: UnicodeString): UnicodeString;
var
  L, R: Integer;
begin
  L := 1;
  R := Length(S);
  while (L <= R) and ((S[L] = ' ') or (S[L] = #9) or (S[L] = #13) or
    (S[L] = #10)) do
    Inc(L);
  while (R >= L) and ((S[R] = ' ') or (S[R] = #9) or (S[R] = #13) or
    (S[R] = #10)) do
    Dec(R);
  Result := Copy(S, L, R - L + 1);
end;

function LowerW(const S: UnicodeString): UnicodeString;
var
  I: Integer;
  C: WideChar;
begin
  Result := S;
  for I := 1 to Length(Result) do
  begin
    C := Result[I];
    if (C >= 'A') and (C <= 'Z') then
      Result[I] := WideChar(Ord(C) + 32);
  end;
end;

function EqualIW(const A, B: UnicodeString): Boolean;
var
  I: Integer;
  CA, CB: WideChar;
begin
  if Length(A) <> Length(B) then
    Exit(False);
  for I := 1 to Length(A) do
  begin
    CA := A[I];
    CB := B[I];
    if (CA >= 'A') and (CA <= 'Z') then
      CA := WideChar(Ord(CA) + 32);
    if (CB >= 'A') and (CB <= 'Z') then
      CB := WideChar(Ord(CB) + 32);
    if CA <> CB then
      Exit(False);
  end;
  Result := True;
end;

function StartsWithIW(const S, Prefix: UnicodeString): Boolean;
begin
  if Length(S) < Length(Prefix) then
    Exit(False);
  Result := EqualIW(Copy(S, 1, Length(Prefix)), Prefix);
end;

function ExtractFileNameW(const Path: UnicodeString): UnicodeString;
var
  P: Integer;
begin
  P := Length(Path);
  while (P > 0) and (Path[P] <> '\') and (Path[P] <> '/') do
    Dec(P);
  Result := Copy(Path, P + 1, MaxInt);
end;

function GetIniProxyW(const Path: UnicodeString): UnicodeString;
var
  Data: RawByteString;
  Text, Line, Key, Value: UnicodeString;
  P, LineStart, LineEnd, Eq: Integer;
  InSection: Boolean;
begin
  Result := '';
  if not ReadFileBytesW(Path, 16 * 1024 * 1024, Data) then
    Exit;
  Text := UTF8ToW(Data);
  if (Length(Text) > 0) and (Text[1] = #$FEFF) then
    Delete(Text, 1, 1);

  InSection := False;
  P := 1;
  while P <= Length(Text) do
  begin
    LineStart := P;
    while (P <= Length(Text)) and (Text[P] <> #13) and (Text[P] <> #10) do
      Inc(P);
    LineEnd := P - 1;
    if (P <= Length(Text)) and (Text[P] = #13) then
      Inc(P);
    if (P <= Length(Text)) and (Text[P] = #10) then
      Inc(P);

    Line := TrimW(Copy(Text, LineStart, LineEnd - LineStart + 1));
    if (Line = '') or (Line[1] = ';') or (Line[1] = '#') then
      Continue;
    if Line[1] = '[' then
    begin
      InSection := EqualIW(Line, '[drover]');
      Continue;
    end;
    if not InSection then
      Continue;
    Eq := Pos('=', Line);
    if Eq = 0 then
      Continue;
    Key := TrimW(Copy(Line, 1, Eq - 1));
    if not EqualIW(Key, 'proxy') then
      Continue;
    Value := TrimW(Copy(Line, Eq + 1, MaxInt));
    Result := Value;
    Exit;
  end;
end;

function LooksLikeProxyW(const Value: UnicodeString): Boolean;
begin
  Result := False;
  if Value = '' then
    Exit;
  if EqualIW(Value, 'direct') or EqualIW(Value, 'none') then
    Exit;
  Result := Pos(':', Value) > 0;
end;

function MaskCredentialsW(const Value: UnicodeString): UnicodeString;
var
  P, AtPos, I: Integer;
begin
  Result := Value;
  P := Pos('://', Result);
  if P = 0 then
    Exit;
  AtPos := 0;
  for I := P + 3 to Length(Result) do
    if Result[I] = '@' then
      AtPos := I;
  if AtPos = 0 then
    Exit;
  Result := Copy(Result, 1, P + 2) + '***@' +
            Copy(Result, AtPos + 1, MaxInt);
end;

end.

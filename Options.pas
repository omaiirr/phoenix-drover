{ ---------------------------------------------------------------------------
  Options

  Forked from Drover's Options.pas.  The regex based parser is replaced with a
  small hand written one so that the unit builds with Free Pascal / Lazarus
  without pulling in a regular expression package.

  The proxy string keeps the same syntax as Drover:

      host:port
      http://host:port
      http://user:password@host:port
      socks5://host:port
      socks5://user:password@host:port
  --------------------------------------------------------------------------- }

unit Options;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, PhoenixPaths;

const
  DLL_FILENAME = 'drover.dll';
  OPTIONS_FILENAME = 'drover.ini';
  PACKET_FILENAME = 'drover-packet.bin';
  LAUNCHER_FILENAME = 'drover-launcher.exe';
  INSTALL_FOLDER_NAME = 'DroverPhoenix';

type
  TStringArray = array of string;

  TDroverOptions = record
    proxy: string;
  end;

  TProxyValue = record
    isSpecified: Boolean;
    prot: string;
    login: string;
    password: string;
    host: string;
    port: Integer;
    isHttp: Boolean;
    isSocks5: Boolean;
    isAuth: Boolean;

    procedure ParseFromString(url: string);
    function FormatToHttpEnv: string;
    function FormatToChromeProxy: string;
    function FormatToUrl(includeAuth: Boolean = True): string;
  end;

function LoadOptions(filename: string): TDroverOptions;
function SaveOptions(filename: string; opt: TDroverOptions): Boolean;
function GetExtraFilenames(const dir: string; forUninstall: Boolean): TStringArray;

implementation

{ Inverse of the installer's UrlEncodeUserInfo: %HH sequences in proxy
  userinfo are decoded back to the real login/password bytes, so an ini
  written by the installer round-trips through the installer UI. }
function UrlDecodeUserInfo(const S: string): string;
var
  I, V: Integer;
begin
  Result := S;
  I := 1;
  while I <= Length(Result) do
  begin
    if (Result[I] = '%') and (I + 2 <= Length(Result)) then
    begin
      if TryStrToInt('$' + Copy(Result, I + 1, 2), V) and (V >= 0) and
         (V <= 255) then
      begin
        Result[I] := AnsiChar(Byte(V));
        Delete(Result, I + 1, 2);
      end;
    end;
    Inc(I);
  end;
end;

procedure TProxyValue.ParseFromString(url: string);
var
  LText, LProto, LRest, LUserInfo, LHost, LLogin, LPassword: string;
  P, Q, C, LPort: Integer;
begin
  isSpecified := False;
  prot := '';
  login := '';
  password := '';
  host := '';
  port := 0;
  isHttp := False;
  isSocks5 := False;
  isAuth := False;

  LText := Trim(url);
  if LText = '' then
    Exit;
  if (LText = 'direct') or SameText(LText, 'none') then
    Exit;

  P := Pos('://', LText);
  if P > 0 then
  begin
    LProto := LowerCase(Trim(Copy(LText, 1, P - 1)));
    LRest := Trim(Copy(LText, P + 3, MaxInt));
  end
  else
  begin
    LProto := '';
    LRest := LText;
  end;

  if (LProto = '') or (LProto = 'https') then
    LProto := 'http';
  if (LProto <> 'http') and (LProto <> 'socks5') then
    Exit;

  LUserInfo := '';
  Q := LastDelimiter('@', LRest);
  if Q > 0 then
  begin
    LUserInfo := Copy(LRest, 1, Q - 1);
    LRest := Copy(LRest, Q + 1, MaxInt);
  end;

  P := LastDelimiter(':', LRest);
  if P <= 0 then
    Exit;
  LHost := Trim(Copy(LRest, 1, P - 1));
  if not TryStrToInt(Trim(Copy(LRest, P + 1, MaxInt)), LPort) then
    Exit;
  if (LHost = '') or (LPort < 1) or (LPort > 65535) then
    Exit;

  LLogin := '';
  LPassword := '';
  if LUserInfo <> '' then
  begin
    C := Pos(':', LUserInfo);
    if C > 0 then
    begin
      LLogin := UrlDecodeUserInfo(Trim(Copy(LUserInfo, 1, C - 1)));
      LPassword := UrlDecodeUserInfo(Trim(Copy(LUserInfo, C + 1, MaxInt)));
    end
    else
      LLogin := UrlDecodeUserInfo(Trim(LUserInfo));
  end;

  isSpecified := True;
  prot := LProto;
  login := LLogin;
  password := LPassword;
  host := LHost;
  port := LPort;
  isHttp := (LProto = 'http');
  isSocks5 := (LProto = 'socks5');
  isAuth := (LLogin <> '') and (LPassword <> '');
end;

function TProxyValue.FormatToHttpEnv: string;
begin
  if not isSpecified then
    Exit('');
  Result := 'http://';
  if isAuth then
    Result := Result + login + ':' + password + '@';
  Result := Result + host + ':' + IntToStr(port);
end;

function TProxyValue.FormatToChromeProxy: string;
begin
  if isSpecified then
    Result := Format('%s://%s:%d', [prot, host, port])
  else
    Result := '';
end;

function TProxyValue.FormatToUrl(includeAuth: Boolean): string;
begin
  if not isSpecified then
    Exit('');
  Result := prot + '://';
  if includeAuth and isAuth then
    Result := Result + login + ':' + password + '@';
  Result := Result + host + ':' + IntToStr(port);
end;

function LoadOptions(filename: string): TDroverOptions;
begin
  Result := Default(TDroverOptions);
  { TStringArray / string values are UTF-8 throughout this project. }
  Result.proxy := string(WToUTF8(GetIniProxyW(UTF8ToW(RawByteString(filename)))));
end;

function SaveOptions(filename: string; opt: TDroverOptions): Boolean;
var
  Text: UnicodeString;
  H: THandle;
  Data: RawByteString;
  Written: DWORD;
begin
  Result := False;
  Text := '[drover]'#13#10'proxy = ' + TrimW(UTF8ToW(RawByteString(opt.proxy))) +
    #13#10;
  Data := WToUTF8(Text);
  H := CreateFileW(PW(UTF8ToW(RawByteString(filename))), GENERIC_WRITE,
    FILE_SHARE_READ, nil, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
  if H = INVALID_HANDLE_VALUE then
    Exit;
  try
    if Length(Data) > 0 then
    begin
      Written := 0;
      if not WriteFile(H, Data[1], Length(Data), Written, nil) then
        Exit;
      if Written <> DWORD(Length(Data)) then
        Exit;
    end;
    Result := True;
  finally
    CloseHandle(H);
  end;
end;

function GetExtraFilenames(const dir: string; forUninstall: Boolean): TStringArray;
begin
  SetLength(Result, 1);
  Result[0] := PACKET_FILENAME;
end;

end.

{ ---------------------------------------------------------------------------
  Main

  Installer window.  Same layout as Drover's installer, but installs the
  Phoenix payload into %LOCALAPPDATA%\DroverPhoenix and retargets the Sunbird
  shortcuts instead of copying a version.dll into Discord's app folder.
  --------------------------------------------------------------------------- }

unit Main;

{$mode delphi}{$H+}

interface

uses
  Windows, SysUtils, Classes, Controls, Forms, Dialogs, StdCtrls, ExtCtrls,
  Menus, Graphics, LCLIntf, LCLType,
  Options, DiscordFolders, PhoenixPaths, PhoenixProcess, PhoenixInstall;

const
  ABOUT_URL = 'https://github.com/omaiirr/phoenix-drover';

type
  TfrmMain = class(TForm)
    pType: TPanel;
    rbHttp: TRadioButton;
    rbSocks: TRadioButton;
    rbDirect: TRadioButton;
    btnInstall: TButton;
    btnUninstall: TButton;
    eHost: TEdit;
    ePort: TEdit;
    lHost: TLabel;
    lPort: TLabel;
    cbAuth: TCheckBox;
    eLogin: TEdit;
    ePassword: TEdit;
    lLogin: TLabel;
    lPassword: TLabel;
    MainMenu: TMainMenu;
    miAbout: TMenuItem;
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure btnInstallClick(Sender: TObject);
    procedure btnUninstallClick(Sender: TObject);
    procedure miAboutClick(Sender: TObject);
    procedure cbAuthClick(Sender: TObject);
    procedure rbDirectClick(Sender: TObject);
    procedure rbHttpClick(Sender: TObject);
    procedure rbSocksClick(Sender: TObject);
  private
    FSourceDir: UnicodeString;

    function FindMostSuitableOptionsPath: UnicodeString;
    function ValidateAndPrepareProxySettings(out Proxy: string): Boolean;
    function AskClosePhoenix: Boolean;
    procedure ProcessProxyTypeRadioButtonValue;
    procedure ProcessAuthCheckBoxValue;
  public
  end;

var
  frmMain: TfrmMain;

implementation

{$R *.lfm}

const
  MB_TITLE = 'Phoenix Drover';

function U(const S: string): UnicodeString;
begin
  Result := UTF8ToW(RawByteString(S));
end;

function S8(const Text: UnicodeString): string;
begin
  Result := string(WToUTF8(Text));
end;

{ Percent-encode proxy userinfo (login/password) so values containing
  '@', ':', '%', '/' etc. survive being embedded in a proxy URL. }
function UrlEncodeUserInfo(const S: string): string;
var
  I: Integer;
  B: Byte;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    B := Byte(S[I]);
    if ((B >= Byte('0')) and (B <= Byte('9'))) or
       ((B >= Byte('A')) and (B <= Byte('Z'))) or
       ((B >= Byte('a')) and (B <= Byte('z'))) or
       (S[I] = '-') or (S[I] = '_') or (S[I] = '.') or (S[I] = '~') then
      Result := Result + S[I]
    else
      Result := Result + '%' + IntToHex(B, 2);
  end;
end;

procedure InfoBox(const Text: UnicodeString);
begin
  MessageBoxW(0, PW(Text), PW(MB_TITLE), MB_OK or MB_ICONINFORMATION);
end;

procedure ErrorBox(const Text: UnicodeString);
begin
  MessageBoxW(0, PW(Text), PW(MB_TITLE), MB_OK or MB_ICONERROR);
end;

function QuestionBox(const Text: UnicodeString): Boolean;
begin
  Result := MessageBoxW(0, PW(Text), PW(MB_TITLE),
    MB_YESNO or MB_ICONQUESTION) = IDYES;
end;

procedure TfrmMain.FormCreate(Sender: TObject);
var
  OptPath: UnicodeString;
  Opt: TDroverOptions;
  ProxyValue: TProxyValue;
begin
  FSourceDir := DirOfW(ModuleFileNameW(0));

  OptPath := FindMostSuitableOptionsPath;
  if OptPath <> '' then
    Opt := LoadOptions(S8(OptPath))
  else
  begin
    Opt := Default(TDroverOptions);
    Opt.proxy := '';
  end;

  ProxyValue.ParseFromString(Opt.proxy);

  rbHttp.Checked := ProxyValue.isHttp;
  rbSocks.Checked := ProxyValue.isSocks5;
  rbDirect.Checked := not ProxyValue.isSpecified;

  eHost.Text := ProxyValue.host;
  if ProxyValue.port > 0 then
    ePort.Text := IntToStr(ProxyValue.port)
  else
    ePort.Text := '';

  cbAuth.Checked := ProxyValue.isAuth;
  eLogin.Text := ProxyValue.login;
  ePassword.Text := ProxyValue.password;

  ProcessProxyTypeRadioButtonValue;
end;

procedure TfrmMain.FormShow(Sender: TObject);
begin
  ActiveControl := btnInstall;
end;

procedure TfrmMain.miAboutClick(Sender: TObject);
begin
  OpenURL(ABOUT_URL);
end;

function TfrmMain.FindMostSuitableOptionsPath: UnicodeString;
var
  Candidate, Installed: UnicodeString;
begin
  Installed := GetInstalledIniPath;
  if FileExistsW(Installed) then
    Exit(Installed);

  Candidate := PathJoinW(FSourceDir, OPTIONS_FILENAME);
  if FileExistsW(Candidate) then
    Exit(Candidate);

  Result := '';
end;

function TfrmMain.AskClosePhoenix: Boolean;
var
  Info: TPhoenixInstall;
begin
  if not IsPhoenixRunning then
    Exit(True);

  if not QuestionBox('Discord Phoenix is running.'#13#10#13#10 +
    'Close it and continue?') then
    Exit(False);

  if FindPhoenixInstall(Info) then
    TerminatePhoenix(Info);
  Sleep(700);
  Result := True;
end;

procedure TfrmMain.btnInstallClick(Sender: TObject);
var
  Opt: TDroverOptions;
  ErrText: UnicodeString;
  DllPath, LauncherPath, IniPath: UnicodeString;
  PhoenixInfo: TPhoenixInstall;
begin
  DllPath := PathJoinW(FSourceDir, DLL_FILENAME);
  if not FileExistsW(DllPath) then
  begin
    ErrorBox('The file ''' + DLL_FILENAME + ''' is missing.');
    Exit;
  end;

  LauncherPath := PathJoinW(FSourceDir, LAUNCHER_FILENAME);
  if not FileExistsW(LauncherPath) then
  begin
    ErrorBox('The file ''' + LAUNCHER_FILENAME + ''' is missing.');
    Exit;
  end;

  if not ValidateAndPrepareProxySettings(Opt.proxy) then
    Exit;

  { Same check as Drover's "The Discord folder was not found." }
  if not FindPhoenixInstall(PhoenixInfo) then
  begin
    ErrorBox('The Discord Phoenix folder was not found.');
    Exit;
  end;

  if not AskClosePhoenix then
    Exit;

  { Remember the selection next to the installer as well, like Drover does.
    Failing here (read-only folder, for example) is not fatal: the copy that
    matters is written to the install directory. }
  IniPath := PathJoinW(FSourceDir, OPTIONS_FILENAME);
  SaveOptions(S8(IniPath), Opt);

  if not InstallDroverPhoenix(FSourceDir, Opt, ErrText) then
  begin
    ErrorBox(ErrText);
    Exit;
  end;

  InfoBox('Installation complete!'#13#10#13#10 +
    'Discord Phoenix now starts through Phoenix Drover: the normal ' +
    'Phoenix shortcuts point at the launcher. If you had no shortcut, run ' +
    '%LOCALAPPDATA%\DroverPhoenix\' + LAUNCHER_FILENAME + ' instead.');
end;

procedure TfrmMain.btnUninstallClick(Sender: TObject);
var
  ErrText: UnicodeString;
begin
  if not AskClosePhoenix then
    Exit;

  if not UninstallDroverPhoenix(ErrText) then
  begin
    ErrorBox(ErrText);
    Exit;
  end;

  InfoBox('Uninstallation complete. All files have been successfully removed.');
end;

procedure TfrmMain.rbHttpClick(Sender: TObject);
begin
  ProcessProxyTypeRadioButtonValue;
end;

procedure TfrmMain.rbSocksClick(Sender: TObject);
begin
  ProcessProxyTypeRadioButtonValue;
end;

procedure TfrmMain.rbDirectClick(Sender: TObject);
begin
  ProcessProxyTypeRadioButtonValue;
end;

procedure TfrmMain.cbAuthClick(Sender: TObject);
begin
  ProcessAuthCheckBoxValue;
end;

procedure TfrmMain.ProcessProxyTypeRadioButtonValue;
var
  B: Boolean;
begin
  B := not rbDirect.Checked;
  eHost.Enabled := B;
  lHost.Enabled := B;
  ePort.Enabled := B;
  lPort.Enabled := B;
  cbAuth.Enabled := B;

  ProcessAuthCheckBoxValue;
end;

procedure TfrmMain.ProcessAuthCheckBoxValue;
var
  B: Boolean;
begin
  B := cbAuth.Checked and cbAuth.Enabled;
  eLogin.Enabled := B;
  lLogin.Enabled := B;
  ePassword.Enabled := B;
  lPassword.Enabled := B;
end;

function TfrmMain.ValidateAndPrepareProxySettings(out Proxy: string): Boolean;
const
  PROTO_SOCKS5 = 'socks5';
var
  S, Proto, HostName, Login, Password: string;
  IsAuth: Boolean;
  Port: Integer;
begin
  Proxy := '';
  Result := False;

  if rbDirect.Checked then
    Exit(True);

  Proto := '';
  if rbHttp.Checked then
    Proto := 'http';
  if rbSocks.Checked then
    Proto := PROTO_SOCKS5;

  HostName := Trim(eHost.Text);
  Port := StrToIntDef(Trim(ePort.Text), 0);
  IsAuth := cbAuth.Checked;
  Login := Trim(eLogin.Text);
  Password := Trim(ePassword.Text);

  if Proto = '' then
  begin
    ErrorBox('Protocol is not specified.');
    Exit;
  end;
  if HostName = '' then
  begin
    ErrorBox('Invalid host specified.');
    Exit;
  end;
  if (Port < 1) or (Port > 65535) then
  begin
    ErrorBox('Invalid port specified.');
    Exit;
  end;

  if IsAuth and ((Login = '') or (Password = '')) then
  begin
    ErrorBox('Fill in Login and Password or uncheck Authentication.');
    Exit;
  end;

  { Unlike Drover's side-loaded version.dll, Phoenix handles SOCKS5
    authentication itself, so authenticated SOCKS5 is allowed here. }
  S := Proto + '://';
  if IsAuth then
    S := S + UrlEncodeUserInfo(Login) + ':' + UrlEncodeUserInfo(Password) + '@';
  S := S + HostName + ':' + IntToStr(Port);

  Proxy := S;
  Result := True;
end;

end.

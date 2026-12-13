program drover;

{$mode delphi}{$H+}
{$APPTYPE GUI}
{ Application icon (red PD logo; see appicon.rc / drover.ico). }
{$R appicon.res}

uses
  Interfaces, Forms, Main;

begin
  Application.Title := 'Phoenix Drover';
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TfrmMain, frmMain);
  Application.Run;
end.

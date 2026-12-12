{ ---------------------------------------------------------------------------
  drover

  The payload that drover-launcher.exe injects into the Discord Phoenix
  runtime with LoadLibraryW.  The library entry point starts a worker thread
  and returns immediately, so no real work happens under the loader lock.

  See PhoenixPlugin.pas for the hooks and the UDP voice trick.
  --------------------------------------------------------------------------- }

library drover;

{$mode delphi}{$H+}

uses
  Windows, PhoenixPlugin;

begin
  DroverAttach;
end.

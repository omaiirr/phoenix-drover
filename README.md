# Phoenix Drover (Proxy Settings for Discord Phoenix)

Phoenix Drover is a program that forces the Discord Phoenix application for Windows to use a specified proxy server (HTTP or SOCKS5) for TCP connections (chat, updates). This may be necessary because the Discord Phoenix application lacks proxy settings, and the global system proxy is also not used by it.

Additionally, the program slightly modifies Discord Phoenix's outgoing UDP traffic, which helps bypass some local restrictions on voice chats.

The program works locally at the specific process level (without drivers) and does not affect the operating system globally. This approach serves as an alternative to using a global VPN (such as TUN interfaces and others).

Phoenix Drover is a fork of [Discord Drover](https://github.com/hdrover/discord-drover) for the new Rust-based Discord Phoenix client. The original Drover side-loads `version.dll` into Discord, which does not work with Phoenix because its executables only resolve their dependencies from the system folder (`/DEPENDENTLOADFLAG:0x800`). This fork therefore installs a small launcher that starts Phoenix (through Sunbird when present, or directly — Sunbird is not required) with Chromium's `--proxy-server` flag and injects the `drover.dll` payload, which performs the same UDP manipulation as the original.

## Installation

The latest version of the program can be downloaded from the [latest release page](../../releases/latest).

### Automatic Installation

For an easier setup, use the included installer `drover.exe`. Run the program and fill in the proxy settings, then click **Install** to automatically place the necessary files in the correct folder (`%LOCALAPPDATA%\DroverPhoenix`) and point the Discord Phoenix shortcuts and the `Sunbird` autostart entry at `drover-launcher.exe`. Start Discord Phoenix as usual afterwards.

In regions like the UAE, where Discord works but voice chat is blocked, you can use **Direct mode** to bypass voice chat restrictions without a proxy.

To uninstall the program and remove all associated files, run `drover.exe` again and click **Uninstall**.

### Manual Installation

If you prefer manual installation, copy the `drover-launcher.exe`, `drover.dll` and `drover.ini` files (and the optional `drover-packet.bin`) into a folder, for example `%LOCALAPPDATA%\DroverPhoenix`, and run `drover-launcher.exe`. You can also point an existing Discord Phoenix shortcut at `drover-launcher.exe`. The proxy is specified in the `drover.ini` file under the `proxy` parameter, or on the command line with `--proxy`, for example:

```
drover-launcher.exe --proxy socks5://user:password@127.0.0.1:1080
```

### Example `drover.ini` Configuration:

```ini
[drover]
; Proxy can use http or socks5 protocols
proxy = http://127.0.0.1:1080
```

- **proxy**: Defines the main proxy server to use for Discord Phoenix (HTTP or SOCKS5). If left empty, no proxy will be used, but UDP manipulation will still occur to bypass voice chat restrictions (same as Direct mode in the installer).

## Features

- Forces Discord Phoenix to use a specified proxy for TCP connections.
- Slight interference with UDP traffic for bypassing voice chat restrictions. In Direct mode, no proxy is used, only UDP manipulation is performed.
- Supports HTTP and SOCKS5 proxies with authentication (login and password).
- No drivers or system-level modifications are required.
- Works locally at the process level, offering an alternative to global VPN solutions.
- Works with standalone Discord Phoenix installations, and with Phoenix builds inside Discord, Discord Canary and Discord PTB installations.

## Optional `drover-packet.bin`

If a `drover-packet.bin` file is present, its contents are sent at the start of each new outgoing UDP connection, before the built-in UDP manipulation. This can help bypass voice chat restrictions on networks where the built-in manipulation alone is not enough.

The file is re-read before every new connection, so its contents can be edited or replaced while Discord Phoenix is running. There is no need to restart Discord Phoenix to try a different packet; starting a new voice connection is enough.

The file is optional. The built-in UDP manipulation is always performed. `drover-packet.bin` only adds an extra payload before it.

## Building

Requirements: 64-bit Free Pascal 3.2.2 or newer, and Lazarus 2.2 or newer (only for the `drover.exe` installer). From the repository root:

```
fpc -Mdelphi -Twin64 -O2 -Xs -o dist\drover.dll drover.dpr
fpc -Mdelphi -Twin64 -O2 -Xs -WG -o dist\drover-launcher.exe drover-launcher.dpr
lazbuild installer\drover.lpi
copy installer\drover.exe dist\drover.exe
```

The red PD application icons are `drover.ico` (launcher, repository root) and `installer\drover.ico` (installer); see the `appicon.rc` / `appicon.res` files next to each program.

## Differences from Discord Drover

- No `version.dll` side-loading and no files placed inside the Discord Phoenix installation. Everything lives in `%LOCALAPPDATA%\DroverPhoenix`.
- The proxy is passed to Phoenix as `--proxy-server`, so HTTP and SOCKS5 authentication both work.
- The installer offers to close a running Phoenix instance instead of asking you to quit it manually.

## Linux

[Waydrover](https://github.com/omaiirr/waydrover) is the Linux counterpart of this fork. It applies the same idea natively on Linux: a small launcher passes `--proxy-server` to the client and an `LD_PRELOAD` shim performs the same UDP manipulation before the first datagram of each voice socket. It supports Discord Phoenix (standalone and via Sunbird), Electron Discord, and experimentally Vesktop/Equibop-style clients, with per-client installation from a GUI or CLI. See the Waydrover repository for installation (AppImage, .deb/.rpm, Arch and source builds) and details.

## Credits

Original Discord Drover by [hdrover](https://github.com/hdrover/discord-drover). This fork adapts it to Discord Phoenix. Released under the MIT License (see `LICENSE`).

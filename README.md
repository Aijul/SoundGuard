# Sound Guard

[![CI](https://github.com/Aijul/SoundGuard/actions/workflows/ci.yml/badge.svg)](https://github.com/Aijul/SoundGuard/actions/workflows/ci.yml)

Lightweight, zero-dependency Windows utility that stops Windows from automatically hijacking your default audio input (microphone) — and optionally your output (speakers/headphones) — whenever a USB device is plugged in.

![How Sound Guard works](assets/how-it-works.svg)

## Quick Start (Windows 10 / 11)

### Option 1: One-Line Install (PowerShell — recommended)

Open **PowerShell** and paste:

```powershell
irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1 | iex
```

This downloads Sound Guard to `%LOCALAPPDATA%\SoundGuard\`, immediately protects your current default microphone and speakers/headphones, sets up automatic startup at login, and starts Sound Guard in your system tray.

Want to choose specific devices instead (**Setup Install**)?

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1))) -Setup
```

*(You can also pin a specific release tag with `-Version v0.4.5`.)*

### Option 2: Download ZIP (offline / inspect first)

1. Download the latest ZIP from [**Releases**](https://github.com/Aijul/SoundGuard/releases) and extract it.
2. Double-click **`Install.bat`** and choose an option:
   - **`1` — Quick Install (recommended):** Immediately protects your current default microphone and speakers/headphones, sets up automatic startup at login, and starts Sound Guard in your system tray.
   - **`2` — Setup Install (choose devices):** Lists all your connected microphones and speakers/headphones so you can pick the exact device(s) to lock — great if you have many audio devices.
   - **`3` — Uninstall Sound Guard:** Stops Sound Guard and removes it from Windows startup.

## The Problem

Whenever you plug in a USB device that exposes audio endpoints (PlayStation DualSense controllers, webcams, USB headsets, VR headsets, docking stations, monitors, audio interfaces), Windows silently switches your **Default Device** and **Default Communications Device** to it without asking.

## Key Features

- **Instant, event-driven protection:** Runs directly to Windows Core Audio notifications (`IMMNotificationClient`) instead of polling every second. Reverts unwanted auto-switches in milliseconds — before Discord or a game grabs the wrong mic.
- **Zero dependencies & zero internet downloads:** Uses built-in Windows Core Audio COM interfaces (`IMMDeviceEnumerator`, `IMMNotificationClient`, `IPolicyConfig`) via inline C#. No third-party PowerShell modules, no NuGet downloads.
- **Guards microphones and (optionally) speakers/headphones:** Microphones are guarded by default; enable speaker/headphone protection during Setup Install or toggle it anytime from the tray icon.
- **System tray icon with quick Pause / Resume:** Right-click the tray icon to see your locked mic, pause for 15 minutes / 1 hour / indefinitely, toggle output guarding, or open the log file.
- **Clean Task Scheduler startup:** Runs silently at logon without copying scripts to your Startup folder and without requiring Administrator privileges.
- **Rotating logs & CLI status:** Logs every arrival, switch, and revert to `%LOCALAPPDATA%\SoundGuard\soundguard.log`.

## What Sound Guard Does — and Doesn't Do

Transparency matters for any background Windows utility. Here is the exact footprint of Sound Guard:

| Sound Guard DOES | Sound Guard DOES NOT |
| --- | --- |
| Listen to Windows Core Audio endpoint events (`IMMNotificationClient`) | Connect to the internet once installed, check for updates, or send telemetry |
| Restore your default audio device via `IPolicyConfig::SetDefaultEndpoint` | Download third-party modules or binaries |
| Store config, state, and a rotating log in `%LOCALAPPDATA%\SoundGuard\` | Record, listen to, or inspect any audio stream |
| Register a current-user Task Scheduler task (`SoundGuard`) when you install | Require Administrator privileges or modify system drivers/registry keys |
| Run a single transparent `data\SoundGuard.ps1` script you can read in any editor | Use obfuscation, base64 payloads, `Invoke-Expression`, or `-ExecutionPolicy Bypass` in `SoundGuard.ps1` |

## System Tray & Manual Switches

Right-click the green shield icon in your Windows notification area to:

- See whether Sound Guard is **Active** or **Paused** and which microphone is locked.
- **Pause** for 15 minutes, 1 hour, or indefinitely (turns the tray icon amber).
- **Guard Microphones** / **Guard Speakers & Headphones** toggles (saved automatically to `config.json`).
- **Open Log File** or **Open Sound Guard Folder**.
- **Exit Sound Guard**.

> **Note on manual switches right after plugging in a device:**
> If you switch to a device that was *already connected*, Sound Guard immediately adopts your manual choice and protects it going forward. However, if you plug in a brand-new USB device and deliberately select it within the `arrivalGraceSeconds` window (default **15 seconds**), Sound Guard treats that switch as a Windows auto-switch and reverts it. To intentionally switch to a device right as you plug it in, click **Pause** in the tray icon (or wait 15 seconds, then select it).

## Advanced CLI Options

Power users can run `sound_guard.bat` from Command Prompt or PowerShell (installed at `%LOCALAPPDATA%\SoundGuard\sound_guard.bat`, or `data\sound_guard.bat` in the ZIP):

```bat
data\sound_guard.bat             :: Start Sound Guard with system tray icon
data\sound_guard.bat --no-tray   :: Start Sound Guard without a tray icon
data\sound_guard.bat --status    :: Show running state, locked devices, and revert count
data\sound_guard.bat --list      :: List all active Recording and Playback devices
data\sound_guard.bat --pause     :: Pause guarding until resumed
data\sound_guard.bat --resume    :: Resume guarding
data\sound_guard.bat --stop      :: Gracefully stop the running instance
data\sound_guard.bat --version   :: Print Sound Guard version
```

## Configuration

Settings are stored in `%LOCALAPPDATA%\SoundGuard\config.json` (see [`data\config.example.json`](data/config.example.json)):

```json
{
  "guardCapture": true,
  "guardPlayback": false,
  "preferredMic": "",
  "preferredSpeaker": "",
  "arrivalGraceSeconds": 15,
  "showTrayIcon": true
}
```

| Setting | Default | Description |
| --- | --- | --- |
| `guardCapture` | `true` | Protect Default and Communications Recording devices (microphones). |
| `guardPlayback` | `false` | Protect Default and Communications Playback devices (speakers/headphones). |
| `preferredMic` | `""` | Optional partial or full name of a mic to always enforce whenever connected. Leave blank for smart auto-guard. |
| `preferredSpeaker` | `""` | Optional partial or full name of a speaker/headphone output to always enforce when `guardPlayback` is `true`. |
| `arrivalGraceSeconds` | `15` | Window (in seconds) after a USB device arrives during which switches to it are reverted in auto-guard mode. |
| `showTrayIcon` | `true` | Show the system tray icon with pause/resume controls. |

## Logs & Troubleshooting

- Logs are written to `%LOCALAPPDATA%\SoundGuard\soundguard.log` (automatically rotated at 1 MB).
- Run `data\sound_guard.bat --list` to verify how Windows names your audio endpoints and which ones are currently Default.
- If you hit a bug, please open a [Bug Report](../../issues/new?template=bug_report.yml) with your Windows version, `--status`, `--list`, and relevant log lines.

## Uninstall

- **PowerShell one-liner:**
  ```powershell
  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1))) -Uninstall
  ```
  Add `-Purge` to also delete `%LOCALAPPDATA%\SoundGuard\` (config and log files).
- **From the ZIP:** Double-click **`Install.bat`** and choose option **`3` (Uninstall Sound Guard)**.

Both methods stop Sound Guard, remove the `SoundGuard` Task Scheduler task (and any legacy v1 Startup-folder copy), and leave your audio settings untouched.

## Folder Structure

```text
SoundGuard/
├── install.ps1      ← One-line PowerShell installer / uninstaller
├── Install.bat      ← Double-click to install, configure devices, or uninstall
├── README.md        ← Documentation
├── LICENSE          ← MIT License
└── data/            ← Internal scripts (you don't need to touch these)
    ├── SoundGuard.ps1
    ├── sound_guard.bat
    └── config.example.json
```

## License

[MIT](LICENSE)

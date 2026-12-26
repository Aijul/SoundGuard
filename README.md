# Sound Guard

Lightweight, open-source Windows 10/11 utility that stops Windows from automatically switching your default **Output (Speakers / Headphones)** and **Input (Microphone)** whenever a USB device — new or previously used — is plugged in (PS5 DualSense / DS5, webcams, headsets, VR headsets, docks, audio interfaces, etc.).

## Why Sound Guard?

When you plug in a USB device with audio hardware (such as a PlayStation DualSense controller), Windows silently hijacks your **Default Playback Device**, **Default Recording Device**, and **Default Communications Device**.

Sound Guard fixes this cleanly:

- **Zero external dependencies:** Uses Windows' built-in Core Audio COM APIs directly — no PowerShell Gallery modules, no NuGet, no internet required, works on a fresh Windows install right out of the box.
- **Guards both Output (Speakers / Headphones) and Input (Microphone):** Pick your main default Speaker/Headphone and your main default Microphone during setup, or choose Auto-Guard / Skip independently for each.
- **Instant event-driven reaction:** Listens directly to Windows Core Audio notifications (`IMMNotificationClient`) and reverts unwanted switches in milliseconds across Console, Multimedia, and Communications roles.

## Quick Start (Windows 10 / 11)

1. Download or clone this repository.
2. Double-click **`install_startup.bat`**.
3. Pick your main **Output (Speaker / Headphone)** and **Input (Microphone)** from the numbered list:
   - **`[1..N]` (Recommended):** Lock a specific Speaker/Headphone or Microphone as your main default whenever it is connected (even if a DualSense or another USB device was already plugged in at boot).
   - **`[0]` Auto-guard:** Block any newly plugged-in USB device (new or old) from stealing your current default, while still allowing intentional manual switches in Windows Sound Settings.
   - **`[S]` Skip:** Leave that direction (Output or Input) unmanaged by Sound Guard.
4. `install_startup.bat` installs Sound Guard to `%LOCALAPPDATA%\SoundGuard\`, registers it in Windows Startup, starts it silently in the background, and prints its live status to confirm it is running.

## Managing Sound Guard

| File | What it does |
| --- | --- |
| `install_startup.bat` | Runs interactive Speaker/Headphone + Mic setup, installs to Windows Startup, starts Sound Guard, and verifies status. |
| `configure.bat` | Change your main Output (Speaker/Headphone) or Input (Microphone) anytime and restart Sound Guard. |
| `status.bat` | Shows whether Sound Guard is running, your configured devices, current Windows defaults, and recent log entries. |
| `uninstall_startup.bat` | Stops Sound Guard and removes it from Windows Startup. |
| `sound_guard.bat` | Direct launcher (`--configure`, `--status`, `--stop`, `--debug` for live console output). |
| `sound_guard.ps1` | Full open-source core engine using native Windows Core Audio APIs. |

## Troubleshooting

- Double-click **`status.bat`** to verify Sound Guard is **RUNNING** and see the last few log lines from `%LOCALAPPDATA%\SoundGuard\sound_guard.log`.
- To watch events live in a console window while plugging in a USB device (like a DualSense), run:
  ```bat
  sound_guard.bat --stop
  sound_guard.bat --debug
  ```
- Config is stored in `%LOCALAPPDATA%\SoundGuard\config.json` and can be re-configured anytime with `configure.bat`.

## License

[MIT](LICENSE)

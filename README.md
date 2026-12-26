# Sound Guard

Lightweight, open-source Windows utility that stops Windows from automatically hijacking your default audio input (microphone) whenever any USB device — new or previously used — is plugged in.

## The Problem

Whenever you plug in a USB device that exposes a microphone (controllers like PlayStation DualSense, webcams, USB headsets, VR headsets, docking stations, audio interfaces, etc.), Windows frequently switches your **Default Recording Device** and **Default Communications Device** to it without asking.

## How Sound Guard Works

- **Zero-config USB plug-in guard:** Watches your active Windows Recording devices. Whenever any audio input device appears (whether brand new or an old USB device plugged back in), Sound Guard detects the arrival and immediately reverts any automatic Windows switch back to your previous Default and Communications microphone.
- **Respects your manual choices:** If you intentionally switch microphones in Windows Sound Settings to a device that is already connected, Sound Guard adopts your new choice and protects it going forward.
- **Optional preferred mic lock:** Optionally set `SG_PREFERRED_MIC` inside `sound_guard.bat` (e.g., `HyperX`, `Yeti`, `Realtek`) to always lock your input to that microphone whenever it is connected.
- **100% open source & readable:** Plain Windows `.bat` + embedded PowerShell scripts — no compiled binaries, no background services, no bloat.

## Quick Start (Windows 10 / 11)

1. Download or clone this repository.
2. *(Optional)* Open `sound_guard.bat` in Notepad if you want to pin a specific mic via `SG_PREFERRED_MIC`.
3. Double-click **`install_startup.bat`**.
   - Installs the `AudioDeviceCmdlets` PowerShell module for the current user (no admin required).
   - Copies `sound_guard.bat` to your Windows Startup folder.
   - Starts Sound Guard silently in the background immediately.

To run Sound Guard just for the current session without installing to Startup, run `sound_guard.bat --setup` once, then double-click `sound_guard.bat`.

## Configuration

Edit the top of `sound_guard.bat`:

| Variable | Default | Description |
| --- | --- | --- |
| `SG_PREFERRED_MIC` | *(blank)* | Partial name of a mic to always prefer (e.g. `HyperX`). Leave blank for automatic plug-in guard. |
| `SG_POLL_SECONDS` | `1` | How often (in seconds) Sound Guard checks for audio device changes. |
| `SG_ARRIVAL_GRACE_SECONDS` | `15` | Window (in seconds) after a USB device is plugged in during which automatic switches to it are reverted. |

After editing `sound_guard.bat`, re-run `install_startup.bat` so the updated copy is installed and restarted.

## Uninstall / Stop

Double-click **`uninstall_startup.bat`** to stop the background process and remove Sound Guard from Windows Startup.

## Files

- `sound_guard.bat` — Main background guard script (`--setup`, `--stop`, or run silently).
- `install_startup.bat` — Installs dependency, adds Sound Guard to Windows Startup, and starts it.
- `uninstall_startup.bat` — Stops Sound Guard and removes it from Windows Startup.

## License

[MIT](LICENSE)

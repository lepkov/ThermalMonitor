# ThermalMonitor

[![CI](https://github.com/lepkov/ThermalMonitor/actions/workflows/ci.yml/badge.svg)](https://github.com/lepkov/ThermalMonitor/actions/workflows/ci.yml)

A lightweight, **vibecoded** Windows temperature monitoring agent built for personal use. It polls hardware temperature sensors every few seconds, shows a live terminal dashboard with a color-coded system tray icon, and sends batched Telegram alerts when temperatures cross configurable thresholds.

> This is an AI-assisted vibecoded personal gadget: a simple local watchdog, not a hosted SaaS or a production monitoring platform.

## What it does

- **Live monitoring** — reads CPU, GPU, storage, motherboard/EC, and ACPI sensors through `LibreHardwareMonitorLib.dll`.
- **Additional fallbacks** — probes Intel PCH temperature through PawnIO, NVMe/CSMI drives through `smartctl`, and MSI EC/ACPI values when available.
- **Smart alerting** — sends an immediate Telegram alert on threshold breach, suppresses repeat spam while the temperature stays high, and sends a recovery notice once the sensor cools below the hysteresis threshold.
- **Batched delivery** — groups multiple sensors from the same poll into one Telegram message instead of flooding the chat.
- **Persistent state** — keeps per-sensor peaks, alert timestamps, recovery streaks, and retry cooldowns in `state/thermal-state.json`.
- **Task Scheduler support** — installs a hidden, elevated scheduled task that starts at user logon with tray access.
- **Tray UI** — shows overall status with green/yellow/red indicators, lets you open logs, toggle the console window, trigger a test alert, and exit cleanly.
- **Safe secret handling** — the Telegram bot token is loaded from `.env` or environment variables and redacted from logs and error messages.

## Highlights

| Area | Details |
| --- | --- |
| Runtime | PowerShell 7 (`pwsh` ≥ 7.4) on Windows 11 x64 |
| Sensor source | Vendored `LibreHardwareMonitorLib.dll` 0.9.6, `smartctl`, PawnIO Intel PCH module, Windows ACPI/CIM, optional `nvidia-smi` |
| Alert transport | Telegram Bot API `sendMessage` with retry/429 handling |
| Defaults | 5-second poll interval, 5-minute repeat interval, 0–125 °C valid range |
| Thresholds | CPU/GPU/Other: alert above 90 °C, recover at ≤ 85 °C; Storage: alert above 75 °C, recover at ≤ 70 °C |
| Logs | Size-rotated `logs/thermal-monitor.log` (5 MB × 3 by default) |

## Repository layout

```text
ThermalMonitor/
├── assets/                 # Tray icon
├── config/                 # Monitor config and state schema
├── lib/                    # Vendored dependencies (LHM, PawnIO, smartctl)
├── logs/                   # Runtime logs (ignored)
├── scripts/                # Installer, uninstaller, checks, pre-commit gate
├── src/                    # PowerShell modules and CLI entrypoint
├── state/                  # Runtime state (ignored)
└── .env.example            # Secret template
```

## Requirements

- Windows 11 x64 (Windows 10 may work, but it is not the tested path).
- PowerShell 7.4 or newer.
- Administrator privileges for the sensor driver and scheduled task.
- **PawnIO Driver** installed for CPU MSR / Intel PCH telemetry.
- Optional: `nvidia-smi` in `PATH` for NVIDIA GPU fallback readings.
- Optional for development checks: `PSScriptAnalyzer` for linting and Python 3 for the pre-commit gate.

Vendored dependencies in `lib/` do not need to be installed separately.

## Quick start

### 1. Configure secrets

Create a local `.env` file in the repository root (it is ignored by Git):

```dotenv
TELEGRAM_BOT_TOKEN=YOUR_TELEGRAM_BOT_TOKEN_HERE
TELEGRAM_CHAT_ID=YOUR_TELEGRAM_CHAT_ID_HERE
TELEGRAM_THREAD_ID=YOUR_TELEGRAM_THREAD_ID_HERE
```

`TELEGRAM_THREAD_ID` is optional. Set it to a positive integer (other than `1`) to target a Telegram forum topic.

### 2. Adjust the monitor config

Edit [`config/monitor.config.json`](config/monitor.config.json):

- `hostLabel` — label shown in the tray and Telegram messages.
- `telegram.chatId` / `telegram.threadId` — destination chat and optional topic.
- `pollIntervalSeconds` — how often sensors are polled (default `5`).
- `thresholds` — per-category alert and recovery temperatures.
- `recoveryConsecutivePolls` — consecutive cool readings required before a recovery notice.
- `repeatIntervalSeconds`, `repeatBackoffFactor`, `maxRepeatIntervalSeconds`, `escalationStepC`, `escalationCooldownSeconds` — anti-spam, repeat backoff and escalation behavior.

For per-host settings without touching the committed config, create `config/monitor.local.json` next to `config/monitor.config.json` (ignored by Git via `config/*.local.json`). Its top-level keys override the base config; everything else is inherited. This is the recommended way to deploy the same repo on multiple hosts:

```json
{
  "hostLabel": "ELITEBOOK-840-G8",
  "excludeSensorPatterns": ["Distance to TjMax", "Resolution", "Warning Temperature", "Critical Temperature"],
  "sensorOverrides": [
    { "identifierPattern": "^/nvme/[^|]*\\|/nvme/[^|]*/temperature/(10|11)$", "disabled": true }
  ]
}
```

Only `hostLabel` is required for a new host; thresholds, thresholds overrides and sensor overrides can be added per machine. `Import-MonitorConfig` loads `config/<name>.local.json` automatically when present.

### 3. Run it

```powershell
# One-shot sensor snapshot (no Telegram message)
pwsh -NoProfile -File .\src\ThermalMonitor.ps1 -Mode Once

# Send a test alert to Telegram
pwsh -NoProfile -File .\src\ThermalMonitor.ps1 -Mode TestAlert

# Run the continuous monitor
pwsh -NoProfile -File .\src\ThermalMonitor.ps1 -Mode Watch
```

Use `-NoTray` with `-Mode Watch` if you are running in a headless or non-interactive session.

### 4. Install auto-start

From the tray menu, right-click the ThermalMonitor icon and toggle **Enable Autostart on logon** / **Disable Autostart on logon** (UAC may prompt once). The app registers or removes the same scheduled task automatically.

Or run an elevated PowerShell 7 prompt:

```powershell
pwsh -NoProfile -File .\scripts\Install-Task.ps1
```

The script registers an interactive, highest-privilege scheduled task named `ThermalMonitor` that starts at user logon. To remove it:

```powershell
pwsh -NoProfile -File .\scripts\Uninstall-Task.ps1
```

## Modes

| Mode | Description |
| --- | --- |
| `Watch` | Default continuous monitoring loop with tray dashboard and Telegram alerts. |
| `Once` | Reads sensors, prints a formatted table, and exits without sending alerts. |
| `TestAlert` | Sends a test notification to the configured Telegram chat/topic and exits. |

## Alert behavior

1. A sensor crossing its alert threshold enters `Alerting` and is added to the current batch.
2. Sensors from the same poll are grouped into one message and sorted hottest-first.
3. While the temperature remains elevated, repeats are rate-limited by `repeatIntervalSeconds` and multiply by `repeatBackoffFactor` after each repeat (capped at `maxRepeatIntervalSeconds`); a further jump of `escalationStepC` can trigger an earlier notice after `escalationCooldownSeconds`.
4. When a sensor stays at or below its recovery threshold for `recoveryConsecutivePolls` polls, a recovery message is sent.
5. Failed Telegram deliveries are retried with backoff, and the cooldown is recorded so a temporarily missed alert is not silently lost.

> Telegram messages and tray/UI labels are in English.

## Configuration notes

- `minValidTempC` / `maxValidTempC` filter phantom readings such as disconnected channels reporting `127 °C` or `255 °C`.
- `excludeSensorPatterns` can hide noisy sensors by name or identifier regex (for example, `Distance to TjMax` and `Resolution`).
- `sensorOverrides` can disable a sensor or override its alert/recovery threshold.
- `statePath` and `logging.logPath` are resolved relative to the repository root unless an absolute path is provided.
- The state file is written atomically and validated on load.

## Development and verification

```powershell
# Full local verification: AST parse, contract/config typecheck, lint, pre-commit gate
pwsh -NoProfile -File .\scripts\check.ps1
```

Individual pieces:

- [`scripts/pre-commit-gate.py`](scripts/pre-commit-gate.py) — scans for secrets and forbidden runtime artifacts.

Before publishing or sharing the repository, keep `.env`, `logs/`, and `state/` local. They are listed in `.gitignore` and should never be committed.

## Privacy and safety

- Never commit `.env` or a real Telegram bot token.
- `.env.example` contains placeholders only.
- The monitor redacts the bot token from logs and error messages.
- Use a dedicated Telegram bot and restrict it to the chat or topic you intend to notify.
- This project is provided as a personal-use example; review thresholds and sensor behavior on your own hardware before relying on it.

## How this was built

This project was built AI-assisted (vibecoded) as a personal tool, but shipped with the same engineering gates I use in production work:

- **Contract first** — sensor/alert contracts in `src/Contracts.ps1`, runtime config validated against `config/monitor.config.json` and `thermal-state.schema.json`.
- **Lint as a gate** — `PSScriptAnalyzer` with `PSScriptAnalyzerSettings.psd1` (Error + Warning), currently 0 findings.
- **Secret gate** — `scripts/pre-commit-gate.py` blocks `.env` files, runtime logs/state, private keys and token-shaped literals in tracked files.
- **One local command** — `pwsh -File .\scripts\check.ps1` runs AST parse, contract/config typecheck, lint and the pre-commit gate (see "Development and verification").
- **CI** — GitHub Actions runs the AST parse, PSScriptAnalyzer, JSON validation and the pre-commit gate on every push/PR (`.github/workflows/ci.yml`). The full contract typecheck stays a Windows-local step because the tool itself is Windows-only.
- **Secrets by environment** — the Telegram token comes from `.env`/environment variables only, is redacted from logs, and `.env.example` contains placeholders.

AI assistance was used for drafting and iteration; architecture decisions, thresholds, safety behavior and every merge were reviewed by a human. That is the deal of practical vibecoding: speed from the model, accountability from the engineer.

## License

MIT — see [LICENSE](LICENSE). Vendored third-party binaries in `lib/` remain under their own upstream licenses.

# ThermalMonitor — Requirements & Dependencies

Полный перечень системных требований, рантайма, драйверов, встроенных библиотек и инструментов проверки для `ThermalMonitor` (`LPKV-MSI-LAPTOP`).

---

## 1. Системный рантайм и ОС

| Компонент | Требование / Версия (проверено) | Назначение |
| --- | --- | --- |
| **ОС** | Windows 11 Pro (x64) | Целевая платформа, Task Scheduler, WinForms Tray, WMI/CIM |
| **PowerShell** | `pwsh` >= 7.4 (проверено на `7.7.0`) | Исполнение всех модулей и скриптов (`#Requires -Version 7.4`) |
| **.NET Runtime** | .NET Desktop Runtime (в комплекте `pwsh` 7.7 / .NET 11 + Desktop) | `System.Windows.Forms` (`NotifyIcon`), `System.Drawing`, `LibreHardwareMonitorLib.dll` (`net10.0`) |
| **Права** | Администратор (`RunAsAdmin` / `RunLevel Highest`) | Доступ к драйверу `PawnIO` (CPU MSR, Intel PCH), `smartctl` CSMI/NVMe, `MSI_ACPI` |

---

## 2. Драйверы и системные сервисы

| Компонент | Где находится / Версия | Назначение и статус |
| --- | --- | --- |
| **PawnIO Driver** *(обязателен для CPU/PCH)* | `C:\Program Files\PawnIO\PawnIOLib.dll` + служба ядра `PawnIO` (`2.2.0.0`) | Подписанный драйвер ядра для чтения CPU MSR и `IntelPCHThermal.bin` |
| **Windows ACPI / CIM** | Встроено в Windows (`Win32_PerfFormattedData_Counters_ThermalZoneInformation`, `MSAcpi_ThermalZoneTemperature`) | Чтение `ACPI \_TZ.THRM` |
| **MSI Foundation / ACPI WMI** *(опционально)* | `C:\Program Files (x86)\MSI\MSI NBFoundation Service\MSIWMIACPI2.dll` | Чтение данных `MSI_ACPI` EC на ноутбуках MSI |
| **NVIDIA Driver / `nvidia-smi`** *(опционально)* | `nvidia-smi` в `PATH` | Fallback для температуры GPU, если LHM не вернул датчик NVIDIA |

---

## 3. Встроенные зависимости в репозитории (`lib/`)

Библиотеки поставляются в `lib/` и не требуют отдельной установки:

### 3.1. `lib/lhm/` — LibreHardwareMonitorLib (`0.9.6.0`, target `net10.0`)
- `LibreHardwareMonitorLib.dll` (`0.9.6+3d331e3370efb858411f19511373eff65a218701`)
- Зависимости NuGet пакета `LibreHardwareMonitorLib`:
  - `BlackSharp.Core.dll` (`1.0.7`)
  - `DiskInfoToolkit.dll` (`1.1.2`)
  - `HidSharp.dll` (`2.6.4`)
  - `RAMSPDToolkit-NDD.dll` (`1.4.2`)
  - `System.CodeDom.dll` (`10.0.2`)
  - `System.IO.FileSystem.AccessControl.dll` (`5.0.0`)
  - `System.IO.Ports.dll` (`10.0.3`)
  - `System.Management.dll` (`10.0.2`)
  - `MonoPosixHelper.dll`, `libMonoPosixHelper.dll` (`Mono.Posix.NETStandard 1.0.0`)

### 3.2. `lib/pawnio/` — Модуль Intel PCH
- `IntelPCHThermal.bin` (подписанный модуль из `namazso/PawnIO.Modules` `0.2.12`) — температура чипсета Intel (например, `Intel HM570 PCH`, PCI ID `0x438B`)
- `PawnIOLib.dll` (`2.0.0`, fallback-копия на случай отсутствия в `C:\Program Files\PawnIO\`)

### 3.3. `lib/smartmontools/` — NVMe / CSMI Storage SMART
- `smartctl.exe` (`smartmontools 7.5` r5714, standalone Win64) — чтение температур физических NVMe SSD за контроллером `Intel RST VMD` (`iaStorVD`, порты `/dev/csmi0,0..3`) и обычных дисков

---

## 4. Инструменты разработки и проверки (Dev / CI)

| Инструмент | Версия / Стандарт | Как используется | Установка (если отсутствует) |
| --- | --- | --- | --- |
| **PSScriptAnalyzer** | `1.25.0` | Линтинг всех `*.ps1` в `scripts/check.ps1` | `Install-PSResource PSScriptAnalyzer -Scope CurrentUser` |
| **Python 3** | `3.14.10` (только stdlib) | Проверка секретов и запрещённых файлов в `scripts/pre-commit-gate.py` | `winget install Python.Python.3.14` |
| **Pester** *(опционально для `tests/`)* | 5.x+ (для smoke-тестов из `MVP-BRIEF.md`) | Запуск `Invoke-Pester .\tests\Smoke.Tests.ps1` | `Install-PSResource Pester -Scope CurrentUser` |

---

## 5. Конфигурация и секреты

1. Скопируйте `.env.example` в `.env` в корне репозитория и задайте:
   - `TELEGRAM_BOT_TOKEN` — токен бота Telegram (обязателен для `-Mode Watch` и `-Mode TestAlert`)
   - `TELEGRAM_CHAT_ID` — ID чата/супергруппы (по умолчанию `-1003567671011`)
   - `TELEGRAM_THREAD_ID` — ID топика (по умолчанию `3526`)
2. Основные настройки порогов, интервалов и логирования хранятся в [config/monitor.config.json](config/monitor.config.json).

---

## 6. Быстрая проверка зависимостей

```powershell
pwsh -NoProfile -File .\scripts\check.ps1
pwsh -NoProfile -File .\src\ThermalMonitor.ps1 -Mode Once
```

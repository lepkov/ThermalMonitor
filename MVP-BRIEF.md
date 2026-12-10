# MVP-BRIEF: ThermalMonitor (LPKV-MSI-LAPTOP)

> Спецификация локального агента термомониторинга и Telegram-алертинга для `LPKV-MSI-LAPTOP`.
> Документ служит единым контрактом для шагов реализации (`AGENTS.md`, `quickstart.md`).

---

## 1. Цель и скоуп

### 1.1. Контекст и проблема
Ноутбук **`LPKV-MSI-LAPTOP`** (MSI GE76 Raider 11UH-441RU, Intel Core i7-11800H, NVIDIA GeForce RTX 3080 Laptop GPU, Windows 11 Pro) временно работает без CPU-кулера. Температура CPU и смежных узлов может резко вырасти под нагрузкой, поэтому нужен лёгкий фоновый мониторинг с мгновенным оповещением в Telegram.

### 1.2. Цель MVP
Запустить на `LPKV-MSI-LAPTOP` автономный фоновый агент на PowerShell 7 (`pwsh`), который каждые 5 секунд считывает все доступные температурные датчики через установленную библиотеку `LibreHardwareMonitorLib.dll` и отправляет в Telegram:
1. **Мгновенный алерт** при превышении порога (`> 90 °C` для CPU/GPU/прочих, `> 75 °C` для накопителей).
2. **Антиспам-повтор** раз в 5 минут, пока перегрев сохраняется.
3. **Уведомление о возврате в норму** после остывания ниже порога гистерезиса.

### 1.3. Границы скоупа (YAGNI)
- **Входит в MVP:** только локальный агент для `LPKV-MSI-LAPTOP`, Telegram-уведомления в топик `Alerts`, конфигурация, состояние/логи, скрипты проверки и установки в Task Scheduler Windows.
- **НЕ входит в MVP:** поддержка `LPKV-HP-WIN` и `home-server` (Ubuntu), веб-дашборд, база таймсерий/графики, автовыключение или принудительный троттлинг ОС, удалённый опрос по сети.

---

## 2. Целевая среда и стек

| Компонент | Решение |
| --- | --- |
| **Рантайм** | PowerShell 7 (`pwsh` >= 7.4; на хосте проверен `pwsh 7.7.0`, загрузка `LibreHardwareMonitorLib.dll` и `System.Management` в `pwsh 7.7.0` подтверждена). |
| **Источник сенсоров** | Прямая загрузка `LibreHardwareMonitorLib.dll` (`v0.9.6.0` из WinGet-пакета `LibreHardwareMonitor.LibreHardwareMonitor_Microsoft.Winget.Source_8wekyb3d8bbwe`) в долгоживущем процессе `pwsh`. |
| **Fallback GPU (диагностика)** | Опциональная перекрёстная проверка через `nvidia-smi --query-gpu=name,temperature.gpu --format=csv,noheader,nounits`, если LHM временно не отдал датчик NVIDIA. |
| **Транспорт алертов** | Прямой HTTPS POST в Telegram Bot API (`sendMessage`) через `Invoke-RestMethod` (TLS 1.2+). |
| **Автозапуск** | Windows Task Scheduler (`RunLevel Highest`, триггер `AtStartup` + `AtLogOn`, скрытый оконный режим без консольного окна, автоперезапуск при падении). |
| **Контроль качества** | `PSScriptAnalyzer` (lint), PowerShell AST/syntax check, Pester 5+ (smoke-тесты), `python scripts/pre-commit-gate.py --all` (или `scripts/pre-commit-gate-mvp.py --all`). |

### Критическая особенность Windows-драйвера LHM
Драйвер LibreHardwareMonitor (чтение CPU MSR, SuperIO/EC, NVMe SMART) требует **прав администратора** (`RunLevel Highest`).
- Агент при старте проверяет привилегии и факт получения хотя бы одного CPU/GPU датчика.
- Если прав не хватает или температурные датчики не найдены, агент **явно** логирует ошибку и отправляет диагностическое предупреждение в Telegram (не завершается тихо и не делает вид, что температура `0 °C`).

---

## 3. Архитектура и вертикальные слайсы

Проект строится из 4 изолированных модулей с чёткими границами файлов (для параллельной сборки и простого ревью):

```text
C:\Docker\ThermalMonitor\
├── config\
│   └── monitor.config.json       # Несекретные настройки: пороги, интервалы, фильтры, chat/thread ID
├── src\
│   ├── Contracts.ps1             # Общие структуры данных (SensorReading, MonitorConfig, AlertAction, SensorState)
│   ├── Sensors.ps1               # Инициализация/опрос/закрытие LibreHardwareMonitorLib.dll + фильтр датчиков
│   ├── AlertEngine.ps1           # Машина состояний, гистерезис, антиспам, батчинг, сохранение state
│   ├── TelegramNotifier.ps1      # Форматирование сообщений и отправка в Telegram Bot API с retry/backoff
│   └── ThermalMonitor.ps1        # Точка входа CLI (--Mode Watch|Once|TestAlert), цикл опроса, ротация логов
├── scripts\
│   ├── Install-Task.ps1          # Регистрация/обновление задачи в Task Scheduler (RunLevel Highest)
│   ├── Uninstall-Task.ps1        # Удаление задачи из Task Scheduler
│   └── check.ps1                 # Единая проверка: AST parse + PSScriptAnalyzer + pre-commit-gate + Pester smoke
├── tests\
│   └── Smoke.Tests.ps1           # Интеграционные/smoke-тесты по ключевым User Flow
├── .env.example                  # Шаблон секретов (TELEGRAM_BOT_TOKEN=YOUR_BOT_TOKEN_HERE)
├── .gitignore                    # .env, logs/, state/, *.log, *.bak
├── AGENTS.md
└── MVP-BRIEF.md
```

### Жизненный цикл процесса
1. `ThermalMonitor.ps1` загружает `.env` (секреты) и `config/monitor.config.json`.
2. В режиме `Watch` (по умолчанию) **один раз** открывает `LibreHardwareMonitor.Hardware.Computer` (`IsCpuEnabled`, `IsGpuEnabled`, `IsMotherboardEnabled`, `IsStorageEnabled`, `IsMemoryEnabled`, `IsControllerEnabled = $true`).
3. Каждые `PollIntervalSeconds` (по умолчанию `5` сек) обновляет сенсоры через Visitor (`Update()`), собирает `SensorReading[]`, передаёт их в `AlertEngine`, а результирующие батчи событий — в `TelegramNotifier`.
4. В блоке `finally` гарантированно вызывает `$computer.Close()` и сбрасывает актуальный `state/thermal-state.json`.

---

## 4. Сенсоры, фильтрация и пороги

### 4.1. Категоризация и дефолтные пороги

| Категория (`Category`) | Какие HardwareType LHM попадают | Порог тревоги (`AlertThresholdC`) | Порог возврата (`RecoveryThresholdC`) |
| --- | --- | --- | --- |
| `Cpu` | `Cpu` | **`> 90.0 °C`** | **`<= 85.0 °C`** |
| `Gpu` | `GpuNvidia`, `GpuAmd`, `GpuIntel` | **`> 90.0 °C`** | **`<= 85.0 °C`** |
| `Storage` | `Storage` (NVMe / SATA SSD / HDD) | **`> 75.0 °C`** | **`<= 70.0 °C`** |
| `Other` | `Motherboard`, `SuperIO`, `Memory`, `EmbeddedController`, прочие | **`> 90.0 °C`** | **`<= 85.0 °C`** |

### 4.2. Фильтрация невалидных и фантомных датчиков
1. Учитываются только сенсоры с `SensorType == Temperature`.
2. Отбрасываются значения `$null`, `Single.IsNaN`, `<= 0.0 °C` и заведомо нереалистичные выбросы (`>= 130.0 °C`, например, неподключённые каналы SuperIO с заглушкой `127 °C` / `255 °C` — по умолчанию верхний предел валидности `MaxValidTempC = 125.0`, настраивается в конфиге).
3. Поддержка `ExcludeSensorPatterns` (regex по `Name` или `Identifier`, например `Distance to TjMax`, `Resolution`) и `SensorOverrides` (переопределение `AlertThresholdC` / `RecoveryThresholdC` / `Disabled` для конкретного `Identifier`).

---

## 5. Логика алертов, гистерезис и антиспам

### 5.1. Параметры по умолчанию (`config/monitor.config.json`)
- `PollIntervalSeconds`: **`5`**
- `RepeatIntervalSeconds`: **`300`** (5 минут — защита от спама, пока перегрев держится)
- `RecoveryConsecutivePolls`: **`2`** (2 цикла подряд `<= RecoveryThresholdC`, т.е. ~10 секунд, для защиты от кратковременного мигания датчика)
- `EscalationStepC`: **`5.0`** с `EscalationCooldownSeconds`: **`60`** (если температура скакнула ещё на `+5 °C` от последнего отправленного пика, допускается внеочередное предупреждение не чаще 1 раза в 60 секунд)

### 5.2. Машина состояний (per-sensor)
Уникальный ключ датчика: `SensorKey = "<HardwareIdentifier>|<SensorIdentifier>"` (человекочитаемое имя хранится рядом для текста уведомлений).

- **`Normal` -> `Alerting` (Мгновенный алерт):**
  - Условие: `ValueC > AlertThresholdC`.
  - Действие: немедленно ставит в очередь батча событие `Alert`, фиксирует `AlertStartedAt`, `LastAlertAt = Now`, `PeakTempC = ValueC`, `LastNotifiedPeakC = ValueC`, `RecoveryStreak = 0`.
- **`Alerting` -> `Alerting` (Удержание перегрева / Антиспам-повтор):**
  - Условие: `ValueC > RecoveryThresholdC`.
  - Действие: `RecoveryStreak = 0`; обновляет `PeakTempC = max(PeakTempC, ValueC)`.
  - Если `(Now - LastAlertAt) >= RepeatIntervalSeconds` **или** `(ValueC - LastNotifiedPeakC >= EscalationStepC и (Now - LastAlertAt) >= EscalationCooldownSeconds)`: отправляет событие `Repeat`, обновляет `LastAlertAt` и `LastNotifiedPeakC`.
- **`Alerting` -> `Normal` (Возврат в норму):**
  - Условие: `ValueC <= RecoveryThresholdC`.
  - Действие: увеличивает `RecoveryStreak`. Когда `RecoveryStreak >= RecoveryConsecutivePolls`, отправляет событие `Recovery` (с финальным `PeakTempC` и длительностью перегрева) и переводит датчик в `Normal`.

### 5.3. Батчинг (защита от флуда при общем нагреве CPU)
Когда перегревается CPU, одновременно могут превысить 90 °C сразу `CPU Package`, `Core Max` и несколько ядер `CPU Core #1..#8`.
- **Правило:** все события одного типа (или все события одного тика опроса) группируются в **одно сводное Telegram-сообщение** за тик, отсортированное по температуре (от самой горячей к менее горячей), с явным заголовком (`🔥 ПЕРЕГРЕВ`, `🔁 ПЕРЕГРЕВ ПРОДОЛЖАЕТСЯ`, `✅ ТЕМПЕРАТУРА В НОРМЕ`).
- Это исключает спам из 10 сообщений за 5 секунд и защищает от Telegram HTTP 429.

### 5.4. Сохранение состояния и отказоустойчивость
- Текущие состояния `Alerting` датчиков атомарно сохраняются во временный файл + rename в `state/thermal-state.json` (только при изменении состояния или раз в минуту), чтобы после перезапуска скрипта не терять длительность инцидента и не слать лишние дубли.
- Ошибка отправки в Telegram (нет сети, таймаут, HTTP 429 с `retry_after`, 5xx):
  - **Не** обновляет `LastAlertAt` (или переносит повтор на следующий тик после `Cooldown/RetryAfter`), чтобы пропущенный алерт обязательно ушёл при восстановлении связи.
  - Логируется в `logs/thermal-monitor.log` с ротацией по размеру (напр. 5 MB × 3 файла).

---

## 6. Интеграция с Telegram и безопасность

### 6.1. Маршрутизация
- **Supergroup Chat ID:** `-1003567671011`
- **Topic (`Alerts`) Thread ID:** `3526`
- **Формат запроса:** JSON UTF-8 `POST https://api.telegram.org/bot<TOKEN>/sendMessage` с `chat_id`, `message_thread_id` (добавляется, если задано положительное целое значение отличное от `1`), `text`, `disable_web_page_preview = true`.
- Если Telegram вернул `HTTP 400` из-за невалидного `message_thread_id`, ошибка явно логируется (молчаливого падения нет).

### 6.2. Управление секретами
- `TELEGRAM_BOT_TOKEN` задаётся **исключительно** через `.env` в корне `C:\Docker\ThermalMonitor\.env` (или переменную окружения ОС `TELEGRAM_BOT_TOKEN`).
- Файл `.env` добавляется в `.gitignore` и никогда не попадает в Git.
- В репозитории хранится только `.env.example`:
  ```dotenv
  TELEGRAM_BOT_TOKEN=YOUR_TELEGRAM_BOT_TOKEN_HERE
  TELEGRAM_CHAT_ID=-1003567671011
  TELEGRAM_THREAD_ID=3526
  ```
- Токен запрещено печатать в консоль, логи и сообщения об ошибках (при логировании URL маскируется).

### 6.3. Формат сообщений (кратко и информативно)
- **Перегрев / Повтор:**
  ```text
  🔥 LPKV-MSI-LAPTOP: ПЕРЕГРЕВ (> 90 °C)
  • Intel Core i7-11800H / CPU Package: 93.4 °C (порог 90 °C, пик 94.0 °C)
  • Intel Core i7-11800H / Core Max: 94.0 °C (порог 90 °C, пик 94.0 °C)
  Длительность: 00:05:10
  ```
- **Возврат в норму:**
  ```text
  ✅ LPKV-MSI-LAPTOP: ТЕМПЕРАТУРА В НОРМЕ
  • Intel Core i7-11800H / CPU Package: 82.1 °C (пик был 94.0 °C, длительность 00:07:35)
  ```

---

## 7. CLI-интерфейс и установка автозапуска

Точка входа `src/ThermalMonitor.ps1` поддерживает параметры:
- `-Mode Watch` *(по умолчанию)* — постоянный мониторинг в цикле.
- `-Mode Once` — однократный опрос сенсоров с выводом таблицы (имя, категория, идентификатор, текущая °C, порог, статус) в stdout без отправки в Telegram.
- `-Mode TestAlert` — отправка тестового сообщения в топик `Alerts` и вывод результата доставки.
- `-ConfigPath <path>` — путь к `monitor.config.json` (по умолчанию `<repo>\config\monitor.config.json`).

Установка фонового сервиса:
- `scripts/Install-Task.ps1` (требует запуска от администратора) регистрирует задачу `ThermalMonitor-LPKV-MSI-LAPTOP` в Task Scheduler:
  - Запуск `pwsh.exe -NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\Docker\ThermalMonitor\src\ThermalMonitor.ps1" -Mode Watch`
  - `RunLevel Highest` (доступ к драйверу LibreHardwareMonitor).
  - Триггеры: `AtStartup` + `AtLogOn` (чтобы мониторинг стартовал сразу после включения ноутбука).
  - Политика: `MultipleInstances = IgnoreNew`, `ExecutionTimeLimit = PT0S` (без таймаута), `RestartCount = 5`, `RestartInterval = PT1M`.

---

## 8. User Flows и Smoke-тесты (для проверки MVP)

После реализации каждый ключевой поток покрывается автоматическим smoke-тестом в `tests/Smoke.Tests.ps1` (минимум моков, реальные контракты модулей) и проверкой `scripts/check.ps1`:

1. **Flow 1 — Чтение реальных сенсоров (`-Mode Once`):**
   - Запуск `Sensors.ps1` / `ThermalMonitor.ps1 -Mode Once` на `LPKV-MSI-LAPTOP` возвращает валидные показания `SensorReading[]` с корректной категоризацией (`Cpu`, `Gpu`, `Storage`, `Other`) и фильтрацией мусорных значений (при отсутствии прав администратора возвращает явную диагностическую ошибку).
2. **Flow 2 — Жизненный цикл алерта (`AlertEngine`):**
   - Последовательность фиктивных замеров: `88 °C` (молчит) -> `92 °C` (мгновенный `Alert`) -> `91 °C` через 10 с (подавлено антиспамом) -> `93 °C` через 300 с (`Repeat`) -> `84 °C` × 1 (`Alerting`, ждём гистерезис) -> `83 °C` × 2 (`Recovery` и сброс в `Normal`).
   - Проверка сохранения и повторной загрузки `state/thermal-state.json`.
3. **Flow 3 — Батчинг и маршрутизация Telegram (`TelegramNotifier`):**
   - Группировка 5 перегретых датчиков в 1 сообщение; payload содержит `chat_id = -1003567671011` и `message_thread_id = 3526`; при симуляции HTTP 429 / сетевой ошибки транспорт возвращает структурированный отказ без падения и без утечки токена.
4. **Flow 4 — Сквозной CLI smoke (`-Mode TestAlert`):**
   - Реальный запуск `ThermalMonitor.ps1 -Mode TestAlert` (или с локальным HTTP stub-сервером в изолированном тесте, а затем ручная отправка в реальный Telegram топик `Alerts`) доставляет тестовое сообщение и завершается с кодом `0`.

---

## 9. Критерии приёмки MVP

- [ ] На `LPKV-MSI-LAPTOP` `pwsh` считывает температуры CPU, GPU, NVMe/Storage и платы через `LibreHardwareMonitorLib.dll`.
- [ ] При превышении порога (`> 90 °C` или `> 75 °C` для Storage) в течение одного цикла опроса (<= 5 с) приходит сгруппированный алерт в Telegram топик `Alerts` (`chat_id -1003567671011`, `message_thread_id 3526`).
- [ ] Пока перегрев держится, повторные уведомления приходят не чаще раза в 5 минут; после возврата ниже гистерезиса (`<= 85 °C` / `<= 70 °C` на 2 проверках подряд) приходит сообщение о норме.
- [ ] Токен бота хранится только в `.env` / env, нигде не захардкожен и не логируется.
- [ ] `scripts/check.ps1` (AST/синтаксис, `PSScriptAnalyzer`, `pre-commit-gate`, Pester smoke-тесты) проходит полностью без ошибок.
- [ ] Задача в Task Scheduler установлена (или готова к установке одной командой `scripts/Install-Task.ps1`) и подтверждена реальной доставкой тестового алерта в Telegram.

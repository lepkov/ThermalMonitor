# Agent Guidelines — ThermalMonitor (MVP Fast-Track)

> Компактный канон для оркестратора Antigravity Swarm и всех воркеров.

Primary branch: `main`. Контекст и скоуп: `MVP-BRIEF.md`.

## 1. Проект и словарь
* **Цель:** Автономный фоновый агент на `pwsh` для `LPKV-MSI-LAPTOP`, который каждые 5 секунд считывает температуры через `LibreHardwareMonitorLib.dll` и отправляет батч-алерты/повторы/восстановления в Telegram топик `Alerts`.
* **Стек и запуск:** PowerShell 7 (`pwsh` >= 7.4) + `LibreHardwareMonitorLib.dll` (`v0.9.6.0`) + Telegram Bot API + Windows Task Scheduler; dev: `pwsh -NoProfile -File .\src\ThermalMonitor.ps1 -Mode Once`, typecheck/lint: `pwsh -NoProfile -File .\scripts\check.ps1`, smoke: `Invoke-Pester .\tests\Smoke.Tests.ps1`.
* **Словарь терминов:** `SensorReading` = валидированный замер температуры из `Sensors.ps1`; `SensorKey` = `"<HardwareIdentifier>|<SensorIdentifier>"`; `SensorCategory` = `Cpu | Gpu | Storage | Other`; `MonitorConfig` = конфигурация из `config/monitor.config.json`; `SensorState` = состояние датчика (`Normal | Alerting`, `PeakTempC`, `LastAlertAt`, `RecoveryStreak`) в `state/thermal-state.json` (`MonitorStateFile`); `AlertAction` = событие `Alert | Repeat | Recovery | Diagnostic` от `AlertEngine.ps1` для `TelegramNotifier.ps1`; `TelegramSendResult` = структурированный результат отправки без утечки токена.

## 2. Скорость без мусора (MVP-режим)
* **Сначала рабочий код, тесты — на контракты:** НЕ используй строгий TDD и НЕ пиши юнит-тесты с кучей моков на приватные функции/хелперы. Обратная связь при разработке = `typecheck` + `lint` + реальный запуск.
* **Smoke-тесты постфактум:** пиши 1 интеграционный/E2E тест на каждый User Flow из `MVP-BRIEF.md` (реальный вызов, минимум моков). TDD используй только для багфиксов и сложной чистой логики.
* **Доказательство вместо слов:** «готово» = реальный вывод сборки/запуска/теста *после последней правки*.
* **YAGNI и глубокие модули:** делай только то, что есть в `MVP-BRIEF.md`; не плоди лишние обёртки и зависимости; мёртвый код удаляй.

## 3. Надёжность и безопасность
* Никаких пустых `catch`/`except` и silent fallback; явные ошибки в UI/API; валидация внешних входов.
* Ноль секретов в коде, логах и чате (только `.env` + `.env.example` с заглушками); локальные админки на `127.0.0.1`.
* Запрещён обход `pre-commit` хука через `--no-verify`.

## 4. Swarm-дисциплина и Stop-Loss
* **Границы файлов:** правь только файлы своего слайса; общие типы/конфиги меняй только через оркестратора.
* **ЗАПРЕТ `git stash`:** в параллельной работе `stash` уничтожает чужие правки.
* **Stop-Loss (2+1) + Attack the Premise:** после **2** провалов подряд на одной ошибке явно проверь исходную предпосылку, не лепи третью заплатку; после **3** провалов — **стоп** и передай диагностику (`команда → ошибка → проверенные предпосылки`) оркестратору.
* Не молчи при внешнем блокере (нужен ключ/доступ/выбор человека) — сразу верни оркестратору конкретный вопрос.

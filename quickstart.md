Поскольку спек после `/brainstorming` у тебя уже готов, **Фазу 1 (Grill) полностью пропускаем** — просто используй этот файл как `MVP-BRIEF.md`.

### Шаг 1. Подготовь репозиторий (2–3 минуты в PowerShell)

1. Скачай 3 файла из **[SDLC-MVP-AGY-WIN/templates](https://drive.google.com/drive/folders/1ZqSoZi1E5E-zYNFjblxm8IL1Inf6fUU9)**: `AGENTS.md`, `fast-review-prompt.md` и `pre-commit-gate-mvp.py`.
2. В папке нового проекта выполни:

```powershell
git init -b main
mkdir docs, scripts -Force
# Положи свой готовый спек в корень как MVP-BRIEF.md
# AGENTS.md -> в корень (впиши 2 строки: Цель и Стек)
# fast-review-prompt.md -> docs/fast-review-prompt.md
# pre-commit-gate-mvp.py -> scripts/pre-commit-gate.py
Set-Content -Path .git/hooks/pre-commit -Value "#!/bin/sh`npython scripts/pre-commit-gate.py" -Encoding ascii

```

3. Добавь `.gitignore` (`.env`, `logs/`, `data/`, `state/`, `node_modules/`, `.venv/`, `dist/`). Если у твоего стека есть быстрый CLI-генератор (`npm create vite@latest`, `uv init`), прогони его прямо сейчас.
4. Зафиксируй базу:

```powershell
git add .
git commit -m "chore: init repo and mvp brief"

```

### Шаг 2. Скелет и контракты (обычный чат в Antigravity, НЕ Swarm, 10–15 мин)

Открой проект в Antigravity, выбери умную модель (`GPT-SOL-6.2` через OmniRoute) и скорми один промпт, чтобы общие файлы не стали точкой конфликта для роя:

```text
Прочитай AGENTS.md и MVP-BRIEF.md. Подними минимальный рабочий каркас проекта:
1. Настрой зависимости, линтер, тайпчек и команду локального dev-запуска.
2. Создай общие типы, схему хранилища/БД и контракты API/модулей (заглушки с типами).
3. Создай скрипт scripts/check.ps1, который одной командой гоняет typecheck + lint + python scripts/pre-commit-gate.py --all.
4. Проверь, что проект собирается и scripts/check.ps1 зелёный, и сделай коммит "chore: bootstrap skeleton and shared contracts".
Юнит-тесты на этом шаге не пиши.

```

### Шаг 3. Основная сборка в режиме Antigravity Swarm

Переключи Antigravity в **Swarm** (оркестратор — `GPT-SOL-6.2`, воркеры — `deepseek-v4.1-flash-1017`) и запусти сборку одним промптом:

```text
Реализуй всё приложение по MVP-BRIEF.md в режиме Swarm, строго соблюдая AGENTS.md:
1. Разбей работу на 3–5 независимых вертикальных слайсов с непересекающимися директориями/файлами, чтобы воркеры не конфликтовали.
2. НИКАКОГО строгого TDD и юнит-тестов с моками на приватные функции. Пиши рабочий код сразу; проверяйся через typecheck, lint и реальный запуск.
3. Запрещены git stash и --no-verify.
4. Stop-Loss: 2 провала подряд на одной ошибке -> проверь исходную предпосылку (Attack the Premise); 3 провала -> стоп и возврат диагностики оркестратору.
5. После склейки всех слайсов прогони .\scripts\check.ps1, запусти приложение и подтверди, что оно стартует без ошибок.

```

### Шаг 4. Smoke-тесты, быстрый ревью и приёмка (20–30 мин)

1. **Smoke-тесты постфактум** (в том же окне, когда приложение уже запускается):

```text
Напиши по 1 интеграционному/smoke-тесту на каждый ключевой User Flow из MVP-BRIEF.md (реальный вызов, минимум моков). НЕ тестируй приватные хелперы и вёрстку. Прогони .\scripts\check.ps1 и smoke-тесты до зелёного статуса и сделай коммит.

```

2. **Один проход быстрого ревью:** открой **новый чистый чат** на `GPT-SOL-6.2` и напиши:

```text
Проведи ревью проекта строго по инструкциям из docs/fast-review-prompt.md.

```

Поправь только найденные `blocker`-ы (если они есть).
3. **Финальная проверка глазами (10–15 мин):** запусти приложение, прокликай все основные сценарии и, если всё работает, зафиксируй MVP:

```powershell
git tag -a v0.1.0-mvp -m "Working MVP"

```
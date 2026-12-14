# Разработка и локальный запуск

[Документация](README.md) · [Архитектура](ARCHITECTURE_RU.md) · [Путеводитель по коду](INTERVIEW_GUIDE_RU.md)

Команды выполняются из корня репозитория. Для работы с исходниками интерфейса нужны Python 3.9+ и Node.js 20+ с npm. В [GitHub Actions](../.github/workflows/tests.yml) для интерфейса используется Node.js 22. Чтобы просто посмотреть панель, достаточно [готового Preview и Python 3.9+](../START_HERE_RU.md#демо-без-игры).

## Панель на вымышленных данных

```powershell
cd ui
npm ci
npm run build
cd ..
python tools/preview_ui.py --demo
```

Локальный сервер по умолчанию слушает `http://127.0.0.1:8770/`. Параметр `--port 0` выбирает свободный порт, `--no-browser` отключает автоматическое открытие страницы. Остановить сервер можно сочетанием Ctrl+C. После изменения кода в `ui/src/` повтори сборку.

Выбери IS-7 и период 10 боёв. Открой «Прогресс», затем «Динамика и цели». Сравни две соседние точки скользящего среднего и две непересекающиеся серии в [Session Coach](SESSION_COACH_RU.md). Соседние точки имеют девять общих боёв, а периоды Coach не пересекаются.

## Просмотр своей истории

```powershell
python tools/preview_ui.py --data "D:/your-folder/battles.jsonl" --account "ID_АККАУНТА"
```

Подставь свой путь и ID локально. По умолчанию доступно только чтение. Для сохранения профиля, целей и CSV добавь `--allow-write`. Перед записью в папку мода закрой игру. Настройки и экспорт создаются рядом с журналом, сам журнал при этих операциях сохраняется без изменений.

Прежний `goals.json` остаётся источником целей, пока пользователь не сохранит собственный набор в профиле. Указать файл можно через `--goals`. В этом примере использован прежний текстовый ключ машины для вымышленного аккаунта.

```json
[
  {"account_id": "demo", "vehicle": "IS-7", "target_avg_damage": 2700, "window": 10}
]
```

Старая подпись связывается с машиной только при точном однозначном соответствии в истории этого аккаунта. Цель без `account_id` применяется к каждому видимому аккаунту отдельно. [Правила совместимости и экспорта](DATA_AND_UI_RU.md)

## Тесты и сборка

Сначала проверь Python, воспроизведение событий на тестовых данных и соответствие примеров контракту интерфейса.

```powershell
python -m compileall -q src tools tests
python -m unittest discover -s tests -v
python tools/simulate_capture.py
python tools/generate_ui_fixtures.py --check
python tools/benchmark.py --battles 10000 --goals 30
```

Если зависимости уже установлены на этапе сборки, вернись в корень проекта и запусти проверки интерфейса. При первом запуске выполни `npm ci` после перехода в `ui`.

```powershell
cd ui
npm run typecheck
npm test
npm run build
npx playwright install chromium
npm run test:browser
cd ..
```

Тесты менеджера требуют Windows и Windows PowerShell 5.1. Для проверки совместимости с игровым интерпретатором в CI используется отдельный CPython 2.7. Проверь в отчёте, какие тесты локальная среда пропустила. Сценарии Chromium охватывают браузерный интерфейс. Для встроенного Gameface есть [отдельный план](CHECK_CLIENT_RU.md).

Для упаковки нужны собранный `ui/dist` и настоящий CPython 2.7. В примере собирается версия 2.0.0-rc8.

```powershell
python tools/build.py --python2 "C:/Python27/python.exe"
python tools/build.py --verify "dist/ru.tanksession.analytics_2.0.0-rc8.mtmod"
python tools/package_release.py --tag v2.0.0-rc8
```

Команда `--verify` сверяет состав, CRC, метаданные и заголовки байткода без исполнения архива. Аргумент `--tag` у упаковщика проверяет номер версии. Локальная сборка не создаёт тег на GitHub. Чтобы изучить исходники опубликованного пакета, открой [снимок по тегу RC8](https://github.com/xeemoff/tanksession-analytics/tree/v2.0.0-rc8).

[Сборка и тесты C++23](NATIVE_CORE_RU.md) · [Подготовка выпуска](RELEASE_RU.md)

## Диагностика и обслуживание

```powershell
python tools/diagnose_log.py --log "D:/your-folder/python.log" --json
python tools/maintain_data.py --data "D:/your-folder/battles.jsonl"
```

Первая команда собирает диагностические счётчики, вторая проверяет журнал без изменения записей. Для уплотнения журнала закрой игру и панели, затем добавь `--compact` ко второй команде. Инструмент сохраняет резервную копию исходных байтов. Журнал рассчитан на один процесс записи.

## Прежняя браузерная панель

Для старого интерфейса с фильтрами дат сохранены `demo_dashboard.cmd` и `start_dashboard.cmd`. Панель по умолчанию открывается на `http://127.0.0.1:8765/`. Эти команды запускают её с разными источниками данных.

```powershell
python tools/launch_dashboard.py --demo
python tools/launch_dashboard.py --game-dir "D:/Games/Tanki"
python tools/launch_dashboard.py --data "D:/your-folder/battles.jsonl" --goals "D:/your-folder/goals.json"
```

В Windows `start_dashboard.cmd` открывает выбор папки через Tkinter. Если журнала ещё нет, панель ожидает первый результат.

<img align="right" width="88" height="88" src="docs/images/tanksession.png" alt="Значок TankSession">

# TankSession Analytics

**Личная статистика завершённых боёв в «Мире танков».** Открой панель по **F8** в ангаре, выбери машину и сравни две серии боёв. Посмотри, как изменились средний урон и медиана и насколько на результат повлиял один удачный бой. История хранится на твоём компьютере.

[![Проверки main](https://github.com/xeemoff/tanksession-analytics/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/xeemoff/tanksession-analytics/actions/workflows/tests.yml)
[![Предварительный выпуск 2.0.0-rc8](https://img.shields.io/badge/prerelease-2.0.0--rc8-b78b42)](https://github.com/xeemoff/tanksession-analytics/releases/tag/v2.0.0-rc8)
[![Лицензия MIT](https://img.shields.io/badge/license-MIT-487659)](LICENSE)

**[Скачать для Windows](https://github.com/xeemoff/tanksession-analytics/releases/download/v2.0.0-rc8/TankSession_Analytics_2.0.0-rc8_Windows.zip)** · [Демо без игры](https://github.com/xeemoff/tanksession-analytics/releases/download/v2.0.0-rc8/TankSession_Analytics_2.0.0-rc8_Preview.zip) · [Что нового в RC8](https://github.com/xeemoff/tanksession-analytics/releases/tag/v2.0.0-rc8) · [Документация](docs/README.md)

> **2.0.0-rc8** опубликован 14 декабря 2026 года для проверки на клиенте **1.47.0.0**. Автоматические проверки пройдены. [Испытания этой сборки в игре](docs/CHECK_CLIENT_RU.md) ещё предстоят.

| Динамика урона и личная цель | Обзор показателей в светлой теме |
|:---:|:---:|
| [![Урон за 24 боя и прогресс цели](docs/images/rc8/hangar-damage.png)](docs/images/rc8/hangar-damage.png) | [![Светлая панель с показателями аккаунта](docs/images/rc8/hangar-v2-light-dashboard.png)](docs/images/rc8/hangar-v2-light-dashboard.png) |

[Все шесть снимков RC8](docs/SCREENSHOTS_RU.md) сделаны в Chromium на вымышленных данных. Нажми на изображение, чтобы рассмотреть его в полном размере.

## Как начать

**Первая установка на Windows**

1. Закрой игру, полностью распакуй Windows-архив и запусти `manager.cmd`. Выбери папку игры и проверь версию клиента. Устанавливать Python или Node.js не нужно.
2. Для окна в ангаре отметь **«Подготовить F8»**. Нажми **«Подготовить / обновить»**, проверь план и подтверди изменения. Для F8 нужен внешний загрузчик OpenWG Gameface 1.2.2.

**Обновление с RC4–RC7**

1. Закрой игру и просмотр истории. В менеджере включи «Учитывать предварительные версии» и нажми **«Проверить обновления»**. Для 2.0.0-rc8 выбери **«Скачать и обновить»**.
2. После перезапуска сверь номер версии в менеджере. В [инструкции по обновлению](docs/INSTALL_RU.md#обновление-с-rc4rc7-до-rc8) показано, как проверить установленный пакет.

**Запуск без консоли.** В RC8 нажми **«Ярлык на рабочем столе»**, даже если у тебя уже есть старый ярлык. Закрой менеджер и запускай его через новый ярлык со значком TS. Сохрани распакованную папку на месте.

**Демо без клиента.** Распакуй Preview и запусти `demo_hangar.cmd` или `python tools/preview_ui.py --demo` с Python 3.9+. Выбери **IS-7** и **10 боёв**, чтобы увидеть готовое сравнение.

[Быстрый старт](START_HERE_RU.md) · [Установка, резервные копии и откат](docs/INSTALL_RU.md) · [Диагностика F8](docs/GAMEFACE_RU.md) · [Архивы и SHA-256](https://github.com/xeemoff/tanksession-analytics/releases/tag/v2.0.0-rc8)

## Что можно узнать

| Вопрос | Где посмотреть |
|---|---|
| Вырос ли урон на выбранной машине? | **Прогресс** и [Session Coach](docs/SESSION_COACH_RU.md) сравнивают два непересекающихся периода по 10, 30 или 100 боёв. Можно оценить влияние лучшего и худшего результата. |
| Какой бой изменил среднее? | На вкладке **«Динамика и цели»** выбери столбец одного из последних 24 боёв или точку скользящего среднего. Рядом виден прогресс личной цели. |
| Где найти конкретный результат? | В **«Истории боёв»** есть поиск, сортировка и подробности. В **«Сводке»** можно сравнить дни, технику и сессии. |
| На каких картах удаётся заработать больше? | **Аналитика** группирует результаты по картам, уровням, классам и нациям. Доступны кредиты за бой, доля побед и средний урон. |
| Что изменилось за месяц? | **Отчёты** охватывают неделю, месяц или всю историю. В **«Настройках»** можно выгрузить в CSV все бои выбранной техники текущего аккаунта. |

**Почему рядом с числом указано количество боёв?** Если из 16 боёв итог кредитов известен только в 13, среднее считается по этим 13. Нулевой доход участвует в расчёте. Прочерк означает, что значения нет. [Формулы и ограничения](docs/DATA_AND_UI_RU.md)

## Как устроен проект

| Компонент | С чего начать чтение кода |
|---|---|
| Игровой адаптер · Python 2.7 | [Получение результата](src/res/scripts/client/gui/mods/tanksession_analytics/game.py) и [хранилище JSONL](src/res/scripts/client/gui/mods/tanksession_analytics/storage.py). Повторная доставка может дополнить запись по паре `(account_id, arena_id)`. Конфликт известных полей отклоняется. |
| Панель · React, TypeScript, Gameface | [Контракт данных](ui/src/contracts.ts) и [обмен с клиентом](ui/src/bridge.ts). Тот же интерфейс можно открыть через [локальный сервер Python 3](tools/preview_ui.py). |
| Менеджер · PowerShell, Windows Forms | [Интерфейс менеджера](installer/TankSession-Manager.ps1) и [обновление](installer/Update-TankSession.ps1). Установка, проверка файлов, диагностика F8 и восстановление из копии. |
| Офлайн-отчёты · C++23, CMake, GoogleTest | [Расчёт статистики](native/src/analytics.cpp) и [протокол](native/src/protocol.cpp). Отдельный процесс получает от Python числовые данные одного аккаунта без его ID. Для игры этот компонент не требуется. |

[Архитектура](docs/ARCHITECTURE_RU.md) · [Путеводитель по исходникам](docs/INTERVIEW_GUIDE_RU.md) · [Сборка и тесты](docs/DEVELOPMENT_RU.md) · [Отчёты C++23](docs/NATIVE_CORE_RU.md)

## Что проверено

Для [коммита RC8](https://github.com/xeemoff/tanksession-analytics/commit/1527a1d20b61dabe029a799afd4f372740ff269e) прошли [9 из 9 заданий основной ветки](https://github.com/xeemoff/tanksession-analytics/actions/runs/49285856805) и [11 из 11 заданий выпуска](https://github.com/xeemoff/tanksession-analytics/actions/runs/49285856705). Проверили Python, C++ и интерфейс, выполнили 52 сценария Chromium и обновление с RC4 на тестовой установке Windows.

[Результаты и контрольные суммы](docs/READINESS_2_0_0_RU.md) · [Протокол проверок в игре](docs/CLIENT_VALIDATION_RU.md) · [История изменений](CHANGELOG.md) · [План развития](docs/roadmap.md)

Нашёл ошибку? [Открой задачу](https://github.com/xeemoff/tanksession-analytics/issues/new) с версиями клиента и мода, шагами, ожидаемым и фактическим результатом. Удали из примеров ID, пути с именами пользователей и другие личные данные. Сохрани у себя полные журналы и резервные копии.

Неофициальный проект для анализа собственных завершённых боёв. Код распространяется по [лицензии MIT](LICENSE). Ресурсы игры и внешний загрузчик OpenWG в поставку не входят.

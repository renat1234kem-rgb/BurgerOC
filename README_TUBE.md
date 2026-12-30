# BurgerTube

Отдельная программа: видео на мониторах / DirectGPU, звук через HQ Speaker, управление с компьютера и телефона.

## Что собрать в игре
- Advanced Computer (отдельный), беспроводной модем.
- Колонка CC (с модом hqspeaker), можно несколько. Не подключай их к главному ПК.
- Экран: Advanced Monitor **или** мониторы + блок DirectGPU рядом (не дальше 16 блоков).

## 1. Сервер на ПК, где запущен мир
Нужны Python 3.11+, ffmpeg (в PATH) и Deno (без него yt-dlp плохо берёт YouTube).

    pip install -U "yt-dlp[default]" pillow
    python tube_server.py

Окно не закрывай. Время от времени обновляй yt-dlp той же командой pip: YouTube часто всё ломает.

## 2. Разреши CC ходить на localhost (один раз)
Файл `saves/<мир>/serverconfig/computercraft-server.toml`. Перед правилом с `host = "$private"` добавь:

    [[http.rules]]
        host = "127.0.0.1"
        action = "allow"

После этого перезайди в мир.

## 3. Файлы
Залей `tube_pc.lua`, `app_tube.lua`, `burgeroc.lua`, `update.lua` в репозиторий BurgerOC, затем:

- Новый компьютер: `wget run https://raw.githubusercontent.com/renat1234kem-rgb/BurgerOC/main/update.lua tube`, потом `reboot`. Введи тот же ключ сети.
- Телефон: `wget https://raw.githubusercontent.com/renat1234kem-rgb/BurgerOC/main/app_tube.lua`, потом `update` и `reboot`. Появится плитка BurgerTube.

Убрать приложение с телефона: `delete app_tube.lua`.

## Пользование
- **Find** → SEARCH: название, ссылка YouTube или прямая ссылка на .mp3/.m3u8 (радио играет без сервера).
- **Set**: тип экрана, Sync (если картинка спешит, жми «-»; если отстаёт, «+»), адрес сервера.

## Ограничения
- Перед стартом ролик скачивается, на длинных это занимает время. Максимум 3 часа, стримы YouTube не поддерживаются.
- Звук слышат те, кто в пределах 32 блоков в момент запуска. Подошёл позже — поставь паузу и сними.
- На стыке 5-минутных кусков звука будет короткая заминка.
- DirectGPU шлёт кадры всем игрокам на сервере, а не только рядом: это нагружает сеть.

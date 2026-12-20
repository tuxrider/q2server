# q2server
Quake 2 another server

Сервер **Quake 2** на q2pro + мод **OpenTDM** + античит/админка **q2admin**.
Порт по умолчанию: `27910/udp`.

## Развёртывание с нуля

```bash
git clone https://github.com/tuxrider/q2server.git ~/q2server
cd ~/q2server

# 1. конфиг: server.cfg намеренно вне git (там реальные пароли)
cp opentdm/server.cfg.example opentdm/server.cfg
$EDITOR opentdm/server.cfg          # CHANGE_ME -> свои пароли, hostname, порт

#    файлы q2admin без них в логе WARNING "could not be found" (тоже вне git):
touch opentdm/q2a_ban.cfg                                  # q2admin дописывает баны сам
cp opentdm/q2a_login.cfg.example  opentdm/q2a_login.cfg    # админы: ник пароль уровень
cp opentdm/q2a_bypass.cfg.example opentdm/q2a_bypass.cfg   # токены обхода античита

# 2. права: git отдаёт .so как 0644, а q2pro без exec-бита не грузит библиотеку
chmod +x q2proded opentdm.sh update-libs.sh opentdm/*.so

# 3. pak0-2.pak (данные игры) кладутся в baseq2/ — в репо их нет по лицензионным причинам

# 4. systemd
sudo cp opentdm.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now opentdm
journalctl -u opentdm -f

sudo ufw allow 27910/udp
```

Строка, подтверждающая успех в логе:
`Q2Admin rXXXX -> opentdm/gamex86_64-opentdm.so`

## Обновление библиотек

`update-libs.sh` тянет OpenTDM из GitHub Releases, а q2admin собирает из git
(в релизах q2admin нет свежих linux-сборок), кладёт на место с режимом `0755`,
делает бэкап в `backups/<timestamp>/` с `manifest.txt` и умеет откатываться.

```bash
./update-libs.sh --check                 # что изменится
./update-libs.sh                          # обновить, спросить подтверждение
./update-libs.sh -t q2admin               # только q2admin
./update-libs.sh --yes --commit --push --restart   # полностью автоматически
./update-libs.sh --restart-force          # перезапустить, не глядя на игроков
./update-libs.sh --restore backups/<timestamp>/gamex86_64.so.r987~a24e67b
```

## Как работает авто-применение (`--restart`)

Перед рестартом скрипт отправляет на игровой порт `rcon <пароль> status` (пароль
читается из `opentdm/server.cfg`, в git он не лежит) и смотрит на вывод q2pro:

| ответ | действие |
|---|---|
| `No UDP clients.` | сервер пуст -> `systemctl restart opentdm.service` |
| есть строки клиентов | рестарт **откладывается** в `backups/.restart-pending` |
| нет ответа / `Bad rcon_password` / непонятно | **не перезапускаю** (консервативно), тоже pending |

Отложенный рестарт скрипт пробует на каждом следующем запуске, пока сервер не
опустеет. Если нужно применить немедленно и с игроками — `--restart-force`.

Рестарт идёт через `sudo -n`, поэтому нужно узкое sudoers-исключение (путь именно
`/usr/bin/systemctl`: sudo сверяет разрешённый путь, а не `/bin/systemctl`):

```bash
sudo sh -c 'echo "proto ALL=(root) NOPASSWD: /usr/bin/systemctl restart opentdm.service" > /etc/sudoers.d/opentdm-restart'
sudo chmod 0440 /etc/sudoers.d/opentdm-restart
sudo -n /usr/bin/systemctl restart opentdm.service   # проверка: должно пройти без пароля
```

Требования для сборки q2admin: `git`, `make`, `gcc` (curl/openssl/sqlite/zlib уже лежат
статическими библиотеками в `deps/x86_64/` самого [q2admin](https://github.com/packetflinger/q2admin)).

## Автообновление по таймеру

Cron на машине не установлен, поэтому `opentdm-update.timer` — на systemd
(он и так PID 1). Раз в сутки в `05:17 ±25м` (`Persistent=true` догоняет пропуск
после простоя) запускается `update-libs.sh --yes --commit --push --restart`: если
новых библиотек нет — не происходит ничего, если есть — ставятся, коммитятся,
пушатся и применяются при пустом сервере (см. раздел выше).

```bash
sudo cp opentdm-update.service opentdm-update.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now opentdm-update.timer

systemctl list-timers opentdm-update.timer      # когда следующий запуск
sudo systemctl start opentdm-update.service     # проверить вручную
journalctl -u opentdm-update.service -n 40      # что произошло
sudo systemctl disable --now opentdm-update.timer   # выключить
```

Чтобы обновлённые библиотеки применялись без ручного рестарта, добавь `--restart`
в `ExecStart` и выдай право без пароля (sudoers выше) — иначе скрипт просто напишет
в лог, что сервер пора перезапустить.

## DNS и OpenTDM API (`Could not resolve ... HTTP functions unavailable`)

Симптом: в логе `WARNING: Could not resolve OpenTDM web API server 'opentdm.org'.
HTTP functions unavailable.` — у мода отключаются конфиги игроков и статистика.

Это не баг резолвера q2pro: `g_tdm_curl.c` зовёт легасишный `gethostbyname()` и
кэширует IP, а повторная попытка происходит **только внутри `TDM_ResetGameState()`**
(инициализация уровня, конец интермиссии, смена карты). На пустом сервере эти события
не происходят, поэтому одна неудача при старте висит до ближайшей смены карты или
рестарта — на практике часы.

Причина неудачи обычно одна: из двух DNS-серверов стабильно работает только
провайдерский. Замеры на этой машине: `91.232.132.10` 25/25 по ~0.6 мс, `1.1.1.1` и
`9.9.9.9` отвечают с первого пакета, а `8.8.8.8` UDP терял ответы (0/25 при таймауте
2 с, во втором прогоне — только со второй попытки). Серверов выдаёт netplan-файл
`/etc/netplan/99-vmmanager.yaml`.

```bash
# рабочий резерв сразу
sudo resolvectl dns ens3 91.232.132.10 1.1.1.1 9.9.9.9
resolvectl flush-caches && getent hosts opentdm.org

# и персистентно (netplan мержит файлы лексикографически, zz- имя идёт после 99-)
sudo tee /etc/netplan/zz-dns.yaml >/dev/null <<'EOF'
network:
  version: 2
  ethernets:
    ens3:
      nameservers:
        addresses: [91.232.132.10, 1.1.1.1, 9.9.9.9]
EOF
sudo netplan try

# крайний случай: вообще обойти DNS (мод строит URL по IP, а Host: берёт из
# g_http_domain, поэтому подмена имени безопасна; не забыть обновить при смене IP)
echo "169.197.131.132 opentdm.org q2admin.org" | sudo tee -a /etc/hosts
```

Быстро оживить API без рестарта процесса: `rcon <пароль> map_restart`.
Ночной таймер делает это сам за счёт `--heal-http` (см. выше), но только если
сервер пуст и порт слушает процесс нашего юнита.

## Структура

| путь | что |
|---|---|
| `q2proded` | [q2pro](https://github.com/skullernet/q2pro) сервер |
| `opentdm.sh` / `opentdm.service` | запуск вручную / systemd |
| `opentdm/gamex86_64.so` | q2admin (цепляет мод ниже) |
| `opentdm/gamex86_64-opentdm.so` | OpenTDM |
| `opentdm/server.cfg` | живой конфиг — **вне git**, `server.cfg.example` — шаблон |
| `opentdm/q2a_login.cfg`, `q2a_bypass.cfg` | пароли/токены q2admin — **вне git**, есть `.example` |
| `opentdm/q2a_ban.cfg` | баны, которые q2admin ведёт сам — **вне git** |
| `opentdm/q2a_log.cfg` | куда писать логи q2admin (шаблон закоммичен) |
| `opentdm-update.service` / `.timer` | ежедневное обновление + авто-применение |
| `backups/.restart-pending` | отложенный рестарт (сервер был занят) |
| `backups/.last-run` | статус каждого запуска: `exit=`, число изменений |
| `backups/<ts>/release-config/` | `server.cfg`/`smartmap.cfg` из архива релиза, для диффа |
| `opentdm/q2admin.cfg`, `anticheat.cfg` | настройки q2admin/античита |
| `opentdm/maps/`, `opentdm/textures/` | карты (`.bsp` + `.filelist`) и текстуры к ним |
| `opentdm/hashes/` | списки хешей для античита |
| `baseq2/` | `pak0-2.pak` (не в этом репо) |

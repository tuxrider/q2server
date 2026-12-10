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
./update-libs.sh --check        # что изменится
./update-libs.sh                # обновить обе библиотеки
./update-libs.sh -t q2admin     # только q2admin
./update-libs.sh --commit --restart
./update-libs.sh --restore backups/<timestamp>/gamex86_64.so.r987~a24e67b
```

Для `--restart` нужен `sudo -n`:
`echo 'proto ALL=(root) NOPASSWD: /bin/systemctl restart opentdm.service' | sudo tee /etc/sudoers.d/opentdm-update`

Требования для сборки q2admin: `git`, `make`, `gcc` (curl/openssl/sqlite/zlib уже лежат
статическими библиотеками в `deps/x86_64/` самого [q2admin](https://github.com/packetflinger/q2admin)).

## Структура

| путь | что |
|---|---|
| `q2proded` | [q2pro](https://github.com/skullernet/q2pro) сервер |
| `opentdm.sh` / `opentdm.service` | запуск вручную / systemd |
| `opentdm/gamex86_64.so` | q2admin (цепляет мод ниже) |
| `opentdm/gamex86_64-opentdm.so` | OpenTDM |
| `opentdm/server.cfg` | живой конфиг — **вне git**, `server.cfg.example` — шаблон |
| `opentdm/q2admin.cfg`, `anticheat.cfg` | настройки q2admin/античита |
| `opentdm/maps/`, `opentdm/textures/` | карты (`.bsp` + `.filelist`) и текстуры к ним |
| `opentdm/hashes/` | списки хешей для античита |
| `baseq2/` | `pak0-2.pak` (не в этом репо) |

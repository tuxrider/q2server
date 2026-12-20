#!/usr/bin/env -S bash -Eeuo pipefail
#
# update-libs.sh — обновление игровых библиотек OpenTDM + q2admin на этом сервере.
#
#   <gamedir>/gamex86_64-opentdm.so   <- https://github.com/packetflinger/opentdm.git
#   <gamedir>/gamex86_64.so           <- https://github.com/packetflinger/q2admin.git
#
# OpenTDM  — по умолчанию берётся готовый linux-x86_64 билд из GitHub Releases
#            (--build-opentdm заставляет собирать из git).
# q2admin  — собирается из git: свежих linux-артефактов в releases нет
#            (последний linux64 zip — r184, 2019 год).
#
# Заменяемые файлы копируются в ./backups/<timestamp>/ вместе с manifest.txt.
#
cd "$(dirname -- "$(readlink -f -- "$0")")"
REPO="$PWD"

# ------------- настройки -------------
OPENTDM_REPO="https://github.com/packetflinger/opentdm.git"
OPENTDM_REF="auto"                           # auto => HEAD-ветка (была master, стала main)
Q2ADMIN_REPO="https://github.com/packetflinger/q2admin.git"
Q2ADMIN_REF="auto"
LIB_OPENTDM="gamex86_64-opentdm.so"
LIB_Q2ADMIN="gamex86_64.so"
SERVICE="${OPENTDM_SERVICE:-opentdm.service}"
GAME_PORT=""                                 # пусто => из server.cfg, иначе 27910
RESTART_WAIT="${RESTART_WAIT:-4}"            # сек. сколько ждать ответа rcon
MIN_SIZE=$((1024 * 1024))

GAME_DIR=""                                  # пусто => авто (opentdm/, затем baseq2/)
TARGETS="all"
MODE_OPENTDM="release"                       # release | build | file
MODE_Q2ADMIN="build"                         # build | file
BACKUP_ROOT="$REPO/backups"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 1)}"
CHECK_ONLY=0; DO_COMMIT=0; DO_RESTART=0; DO_STRIP=0; ASSUME_YES=0; KEEP_TMP=0; DO_PUSH=0; RESTART_FORCE=0; DO_HEAL=0; DO_HEAL_DRY=0
RESTORE=(); OPENTDM_FILE=""; Q2ADMIN_FILE=""

# GCC >= 14 считает старые constructs q2admin ошибкой компиляции — понижаем в warning.
GCC_RELAX="-Wno-error=incompatible-pointer-types -Wno-error=implicit-function-declaration -Wno-error=int-conversion"

# ------------- вывод -------------
c_ok=$'\e[32m'; c_warn=$'\e[33m'; c_err=$'\e[31m'; c_off=$'\e[0m'
# весь лог — в stderr, чтобы stdout оставался чистым для возврата путей из функций
info() { printf '%s\n' "[$(date +%H:%M:%S)] $*" >&2; }
ok()   { printf '%s\n' "${c_ok}[$(date +%H:%M:%S)] $*${c_off}" >&2; }
warn() { printf '%s\n' "${c_warn}[$(date +%H:%M:%S)] $*${c_off}" >&2; }
die()  { printf '%s\n' "${c_err}[$(date +%H:%M:%S)] ошибка: $*${c_off}" >&2; exit 1; }

usage() {
    cat <<'EOF'
Использование: ./update-libs.sh [опции]

  -t, --targets LIST      opentdm, q2admin, all          (по умолчанию all)
  -d, --dir DIR           игровая папка (по умолчанию авто: opentdm/, baseq2/)
      --check             только показать план, ничего не менять
      --build-opentdm     собирать OpenTDM из git, а не брать из Releases
      --opentdm-ref REF   ветка/тег OpenTDM (сборка) или тег релиза
      --q2admin-ref REF   ветка/тег q2admin (по умолчанию main)
      --opentdm-file F    взять gamex86_64-opentdm.so из локального файла
      --q2admin-file F    взять gamex86_64.so из локального файла
      --strip             вырезать debug-информацию из собранных библиотек
                          (по умолчанию нет: релизные артефакты тоже с debug_info,
                           и версия в .so тогда остаётся читаемой)
      --jobs N            параллельность сборки
      --commit            закоммитить результат в git-репозиторий сервера
      --push              git push после коммита (нужен credential helper: gh auth setup-git)
      --restart           systemctl restart opentdm.service (через sudo -n)
                          только если на сервере нет игроков
      --restart-force     перезапустить даже с игроками на сервере
      --port N            порт игрового сервера для проверки (по умолчанию из server.cfg)
      --heal-http         чинить «Could not resolve OpenTDM web API server»:
                          если API не разрезолвлен и сервер пуст -> rcon map_restart
      --heal-dry         то же, но без отправки map_restart (только диагностика)
      --backup-dir DIR    папка бэкапов (по умолчанию ./backups)
      --restore FILE      установить библиотеку из бэкапа (флаг повторяемый)
  -y, --yes               без подтверждения
      --keep-tmp          не удалять временную папку сборки
  -h, --help              эта справка

Примеры:
  ./update-libs.sh --check
  ./update-libs.sh --commit --restart
  ./update-libs.sh -t q2admin --q2admin-ref r1063
  ./update-libs.sh --restore backups/20251208-213000/gamex86_64.so.r987~a24e67b
EOF
}

while (($#)); do
    case "$1" in
        -t|--targets)    TARGETS="${2:?}"; shift 2 ;;
        -d|--dir)        GAME_DIR="${2:?}"; shift 2 ;;
        --check)         CHECK_ONLY=1; shift ;;
        --build-opentdm) MODE_OPENTDM="build"; shift ;;
        --opentdm-ref)   OPENTDM_REF="${2:?}"; shift 2 ;;
        --q2admin-ref)   Q2ADMIN_REF="${2:?}"; shift 2 ;;
        --opentdm-file)  MODE_OPENTDM="file"; OPENTDM_FILE="${2:?}"; shift 2 ;;
        --q2admin-file)  MODE_Q2ADMIN="file"; Q2ADMIN_FILE="${2:?}"; shift 2 ;;
        --strip)         DO_STRIP=1; shift ;;
        --no-strip)      DO_STRIP=0; shift ;;
        --jobs)          JOBS="${2:?}"; shift 2 ;;
        --commit)        DO_COMMIT=1; shift ;;
        --push)          DO_PUSH=1; shift ;;
        --restart)       DO_RESTART=1; shift ;;
        --restart-force) DO_RESTART=1; RESTART_FORCE=1; shift ;;
        --port)          GAME_PORT="${2:?}"; shift 2 ;;
        --heal-http)     DO_HEAL=1; shift ;;
        --heal-dry)      DO_HEAL=1; DO_HEAL_DRY=1; shift ;;
        --backup-dir)    BACKUP_ROOT="${2:?}"; shift 2 ;;
        --restore)       RESTORE+=("${2:?}"); shift 2 ;;
        -y|--yes)        ASSUME_YES=1; shift ;;
        --keep-tmp)      KEEP_TMP=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)               die "неизвестный аргумент: $1 (--help)" ;;
    esac
done

for t in git curl tar file strings; do
    command -v "$t" >/dev/null || die "не найдена утилита: $t"
done
command -v nm >/dev/null || warn "nm нет — проверка экспорта GetGameAPI будет пропущена"

# ------------- утилиты -------------
first() { sed -n '1p'; }          # вместо head: не создаёт SIGPIPE в пайплайне

lib_version() {                    # версия артефакта: сначала из имени файла, потом из .so
    local v=""
    if [[ ! -f "$1" ]]; then printf '-'; return 0; fi
    v="$(basename -- "$1" | grep -oE 'r?[0-9]{2,4}~[0-9a-f]{7}' | first || true)"
    if [[ -z "$v" ]]; then
        v="$(strings -n 4 "$1" 2>/dev/null | grep -oE 'r?[0-9]{2,4}~[0-9a-f]{7}' | first || true)"
    fi
    printf '%s' "${v:-unknown}"
}

remote_head() {                    # короткий hash HEAD ветки/тега
    git ls-remote "$1" "$2" 2>/dev/null | awk 'NR==1 {print substr($1,1,7)}'
}

# короткая ревизия из "r457~91f835f" или "r457.91f835f" (апстрим менял разделитель)
ver_tail() { local v="${1:-}"; printf '%s' "${v##*[~.]}"; }

verify_lib() {                     # это действительно игровой модуль x86-64?
    local f="$1" ft sz
    [[ -f "$f" ]] || die "нет файла: $f"
    sz=$(( $(stat -c%s "$f") ))
    (( sz >= MIN_SIZE )) || die "подозрительно маленький файл ($sz байт): $f"
    ft="$(file -b "$f")"
    grep -q 'ELF 64-bit' <<<"$ft" || die "не ELF 64-bit: $f — $ft"
    grep -q 'x86-64' <<<"$ft"     || die "не x86-64: $f — $ft"
    grep -qE 'shared object|pie executable' <<<"$ft" || die "не shared object: $f — $ft"
    if command -v nm >/dev/null; then
        # ВАЖНО: не использовать grep -q — ранний выход убивает nm через SIGPIPE,
        # а при pipefail статус конвейера станет 141 и ! инвертирует успех в провал.
        if ! nm -D --defined-only "$f" 2>/dev/null | grep -E '\bGetGameAPI\b' >/dev/null; then
            die "нет экспорта GetGameAPI — $f не похож на игровую библиотеку"
        fi
    fi
}

detect_game_dir() {
    local d
    if [[ -n "$GAME_DIR" ]]; then
        [[ -d "$GAME_DIR" ]] || GAME_DIR="$REPO/$GAME_DIR"
        [[ -d "$GAME_DIR" ]] || die "нет игровой папки: $GAME_DIR"
    else
        for d in opentdm baseq2; do
            if [[ -f "$REPO/$d/$LIB_Q2ADMIN" || -f "$REPO/$d/$LIB_OPENTDM" ]]; then GAME_DIR="$REPO/$d"; break; fi
        done
        [[ -n "$GAME_DIR" ]] || die "не нашёл $LIB_Q2ADMIN / $LIB_OPENTDM — укажите --dir"
    fi
    GAME_DIR="$(cd "$GAME_DIR" && pwd)"
}

# полная история обязательна: номер rNNN = число коммитов в ветке
clone_repo() {
    local url="$1" ref="$2" dst="$3"
    info "клонирование $(basename "$url" .git) ($ref)…"
    git clone --quiet --filter=blob:none --branch "$ref" "$url" "$dst" 2>/dev/null \
        || git clone --quiet --branch "$ref" "$url" "$dst" 2>/dev/null \
        || git clone --quiet "$url" "$dst" \
        || die "git clone не удался: $url"
    git -C "$dst" rev-parse --verify -q "$ref^{commit}" >/dev/null \
        || ( cd "$dst" && git checkout --quiet "$ref" ) \
        || die "ref не найден: $ref"
}

build_lib() {     # $1 = каталог исходников; печатает путь к собранному .so
    local src="$1" out
    info "сборка (-j$JOBS) — это занимает ~1 мин…"
    ( cd "$src" && make -j"$JOBS" CC="cc $GCC_RELAX" all ) >"$src/build.log" 2>&1 \
        || { tail -n 25 "$src/build.log"; die "сборка завершилась ошибкой, лог: $src/build.log"; }
    # с 2026 года оба апстрима кладут результат в build-<cpu>/ (BUILDDIR в Makefile);
    # раньше библиотека лежала в корне, поэтому поиск только в "." ломался молча.
    local bd; bd="$(uname -m | sed -e s/i.86/i386/ -e s/amd64/x86_64/)"
    out="$(find "$src" -name '*.so' -not -path "$src/deps/*" -printf '%T@ %p\n' 2>/dev/null \
          | sort -rn | cut -d' ' -f2- | first)"
    [[ -n "$out" ]] || die "сборка прошла, но .so не найден в $src (и в $src/build-$bd) — лог: $src/build.log"
    if (( DO_STRIP )); then strip --strip-debug "$out" 2>/dev/null || warn "strip не применим к $out"; fi
    printf '%s\n' "$out"
}

default_branch() {   # HEAD-ветка репозитория (opentdm переименовал master -> main)
    git ls-remote --symref "$1" HEAD 2>/dev/null | awk '/^ref:/ {sub("refs/heads/", "", $2); print $2; exit}'
}

resolve_ref() {      # $1 = repo, $2 = ref; "auto" -> HEAD-ветка
    if [[ "$2" == auto || -z "$2" ]]; then default_branch "$1"; else printf '%s' "$2"; fi
}

release_asset_url() { # $1 = owner/repo, $2 = тег или "" -> URL x86_64 tar.gz из Releases API
    local json
    json="$(curl -fsSL --connect-timeout 15 "https://api.github.com/repos/$1/releases?per_page=20" 2>/dev/null || true)"
    [[ -n "$json" ]] || return 1
    awk -v want="$2" '
        /"tag_name"/ {
            cur = $2; gsub(/[",]/, "", cur); next
        }
        /"browser_download_url"/ {
            if (cur != "" && (want == "" || cur == want) && $0 ~ /x86_64/ && $0 ~ /tar\.gz/) {
                u = $2; gsub(/[",]/, "", u); print u; exit
            }
        }' <<<"$json"
}

newest_release_tag() {   # численно самый свежий тег rNNN
    git ls-remote --tags --refs "$1" 2>/dev/null | awk '{print $2}' | sed 's|refs/tags/||' \
        | grep -E '^r[0-9]+$' | sort -V | tail -1
}

fetch_opentdm_release() {   # $1 = тег ("" = последний опубликованный релиз)
    local tag="$1" tmp url so
    tmp="$WORK/opentdm-release"; mkdir -p "$tmp"
    local -a urls=()
    # Имена артефактов менялись: r388 был opentdm-r388-linux-x86_64.tar.gz,
    # r457 — opentdm-r457.91f835f-x86_64.tar.gz, поэтому источник истины — API.
    url="$(release_asset_url packetflinger/opentdm "$tag" || true)"
    [[ -n "$url" ]] && urls+=("$url")
    if [[ -n "$tag" ]]; then
        urls+=("https://github.com/packetflinger/opentdm/releases/download/$tag/opentdm-$tag-linux-x86_64.tar.gz")
        urls+=("https://github.com/packetflinger/opentdm/releases/download/$tag/opentdm-$tag-x86_64.tar.gz")
    fi
    (( ${#urls[@]} )) || { warn "не нашёл URL релиза (лимит API? тег: ${tag:-любой})"; return 1; }
    for url in "${urls[@]}"; do
        info "скачивание OpenTDM: $url"
        if curl -fsL --retry 3 --connect-timeout 15 -o "$tmp/opentdm.tar.gz" "$url"; then
            tar xzf "$tmp/opentdm.tar.gz" -C "$tmp" 2>/dev/null || { warn "битый архив: $url"; continue; }
            so="$(find "$tmp" -name 'gamex86_64-opentdm*.so' | sort | tail -1)"
            if [[ -n "$so" ]]; then printf '%s\n' "$so"; return 0; fi
            warn "в архиве нет gamex86_64-opentdm*.so: $url"
        else
            warn "архив недоступен: $url"
        fi
    done
    return 1
}

install_lib() {   # $1 = новый .so, $2 = имя цели; возвращает 1, если файл не изменился
    local src="$1" name="$2" new old="" dst="$GAME_DIR/$2"
    verify_lib "$src"
    new="$(lib_version "$src")"
    if [[ -f "$dst" ]]; then
        old="$(lib_version "$dst")"
        if [[ "$(md5sum <"$src")" == "$(md5sum <"$dst")" ]]; then
            # даже когда файл тот же — проверяю exec-бит: без него q2pro не грузит dll
            if [[ ! -x "$dst" ]]; then chmod 0755 "$dst"; ok "$name: режим поправлен на 0755"; fi
            ok "$name: без изменений ($new)"; return 1
        fi
    else
        warn "$name ещё не установлена в $GAME_DIR"
    fi
    info "$name: $old -> $new"
    mkdir -p "$BACKUP_ROOT/$STAMP"
    printf '*\n' >"$BACKUP_ROOT/.gitignore"      # бэкапы не должны попадать в git
    if [[ -f "$dst" ]]; then cp -a "$dst" "$BACKUP_ROOT/$STAMP/$name.$old"; fi
    # ВАЖНО: именно 0755. q2pro грузит dll через dlopen и при отсутствии
    # execute-бита выдаёт "Can't access ...: Permission denied" (проверено на r388/r1063).
    install -m 0755 "$src" "$dst"
    [[ "$(md5sum <"$dst")" == "$(md5sum <"$src")" ]] || die "не удалось записать: $dst"
    printf '%s\t%s -> %s\t%s\t%s\n' "$name" "${old:-none}" "$new" "$(date -Is)" "$(basename "$src")" \
        >>"$BACKUP_ROOT/$STAMP/manifest.txt"
    ok "установлено: $dst"
    # апстрим кладёт в архив свои server.cfg/smartmap.cfg — сохраняю рядом с бэкапом,
    # чтобы было с чем сравнить свой конфиг после крупного обновления мода
    if [[ "$name" == "$LIB_OPENTDM" && -n "${RELEASE_CFG_DIR:-}" && -d "$RELEASE_CFG_DIR" ]]; then
        if compgen -G "$RELEASE_CFG_DIR/*.cfg" >/dev/null; then
            mkdir -p "$BACKUP_ROOT/$STAMP/release-config"
            cp -a "$RELEASE_CFG_DIR"/*.cfg "$BACKUP_ROOT/$STAMP/release-config/"
            info "конфиги из релиза: $(ls "$BACKUP_ROOT/$STAMP/release-config" | tr '\n' ' ') (сравни со своим: diff -u $GAME_DIR/server.cfg $BACKUP_ROOT/$STAMP/release-config/server.cfg)"
        fi
    fi
    CHANGED+=("$name ${old:-none}->$new")
}

do_restore() {
    local f name
    (( ${#RESTORE[@]} )) || die "--restore требует путь к файлу"
    for f in "${RESTORE[@]}"; do
        [[ -f "$f" ]] || die "нет файла бэкапа: $f"
        case "$(basename -- "$f")" in
            *opentdm*) name="$LIB_OPENTDM" ;;
            *q2admin*|gamex86_64*|gamex86*) name="$LIB_Q2ADMIN" ;;
            *) die "не понял назначение файла: $f (нужно 'opentdm' или 'q2admin' в имени)" ;;
        esac
        info "откат $name <- $f ($(lib_version "$f"))"
        install_lib "$f" "$name" || true
    done
}

do_commit() {
    git -C "$REPO" add -f -- "$GAME_DIR/$LIB_OPENTDM" "$GAME_DIR/$LIB_Q2ADMIN"
    if git -C "$REPO" diff --cached --quiet; then info "в git нечего коммитить"; return; fi
    if git -C "$REPO" commit -q -m "libs: ${CHANGED[*]} ($(date -u +%FT%TZ))"; then
        ok "коммит: $(git -C "$REPO" rev-parse --short HEAD)"
    else
        warn "коммит не создан — настрой identity: git config user.name \"...\" && git config user.email \"...\""
        warn "файлы обновлены и лежат в $GAME_DIR, коммит можно сделать позже: git commit -am \"libs\""
    fi
}

do_push() {
    if ! git -C "$REPO" remote get-url origin >/dev/null 2>&1; then warn "нет remote origin — push пропущен"; return; fi
    local br err; br="$(git -C "$REPO" rev-parse --abbrev-ref HEAD)"; err="$(mktemp)"
    if git -C "$REPO" push -q origin "$br" 2>"$err"; then
        ok "push в origin/$br: $(git -C "$REPO" rev-parse --short HEAD)"
    else
        warn "git push не удался: $(sed -n '1,2p' "$err" | tr '\n' ' ')"
    fi
    rm -f "$err"
}

cfg_value() {   # $1 = имя cvar'а (из $GAME_DIR/server.cfg)
    local f="$GAME_DIR/server.cfg" v=""
    [[ -f "$f" ]] && v="$(grep -oE "set[[:space:]]+$1[[:space:]]+\"[^\"]*\"" "$f" | sed -n 1p | sed -E 's/.*"(.*)"/\1/' || true)"
    printf '%s' "$v"
}

rcon_cmd() {    # $1 = команда rcon; печатает ответ (q2proded r3832 не требует challenge)
    local pw port
    pw="$(cfg_value rcon_password)"; [[ -n "$pw" ]] || return 1
    port="${GAME_PORT:-$(cfg_value net_port)}"; port="${port:-27910}"
    Q2_PW="$pw" Q2_PORT="$port" Q2_T="$RESTART_WAIT" Q2_CMD="$1" python3 - <<'PY' 2>/dev/null
import os, socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(float(os.environ.get("Q2_T", "4")))
s.sendto(b"\xff\xff\xff\xffrcon " + os.environ["Q2_PW"].encode("latin-1") + b" "
         + os.environ["Q2_CMD"].encode("latin-1") + b"\n",
         ("127.0.0.1", int(os.environ["Q2_PORT"])))
try:
    sys.stdout.write(s.recvfrom(65536)[0].decode("latin-1", "replace"))
except Exception:
    pass
PY
}

rcon_status() { rcon_cmd "status"; }

server_state() {  # empty | busy:N | unknown:причина
    command -v python3 >/dev/null || { printf 'unknown:no-python3'; return; }
    local out n
    out="$(rcon_status || true)"
    [[ -n "$out" ]] || { printf 'unknown:no-answer'; return; }
    if grep -qi 'bad rcon_password' <<<"$out"; then printf 'unknown:bad-password'; return; fi
    if grep -qi 'No UDP clients' <<<"$out"; then printf 'empty'; return; fi
    n="$(grep -cE '^ *[0-9]+ +[0-9]+ +[^ ]' <<<"$out" || true)"
    if (( n > 0 )); then printf 'busy:%s' "$n"; else printf 'unknown:no-marker'; fi
}

server_mine() {   # порт слушает процесс именно нашего юнита (иначе rcon-команды не шлём)
    local main owner pp port
    port="${GAME_PORT:-$(cfg_value net_port)}"; port="${port:-27910}"
    command -v ss >/dev/null || return 1
    main="$(systemctl show "$SERVICE" -p MainPID --value 2>/dev/null)"
    owner="$(ss -lunp 2>/dev/null | grep -a ":$port " | grep -oE 'pid=[0-9]+' | first | cut -d= -f2)"
    [[ -n "$main" && "$main" != 0 && -n "$owner" ]] || return 1
    [[ "$owner" == "$main" ]] && return 0
    pp="$(ps -o ppid= -p "$owner" 2>/dev/null | tr -d ' ')"   # q2proded рождается из opentdm.sh
    [[ "$pp" == "$main" ]]
}

console_log() {   # самый свежий лог консоли сервера
    ls -t "$GAME_DIR"/logs/*.log 2>/dev/null | sed -n 1p
}

http_state() {    # ok | broken | unknown:причина — как прошёл резолв OpenTDM API
    local last="" f
    f="$(console_log)"
    [[ -n "$f" ]] && last="$(grep -a "Resolving API server" "$f" | tail -1 || true)"
    if [[ -z "$last" ]]; then
        last="$(journalctl -u "$SERVICE" --no-pager 2>/dev/null | grep -a "Resolving API server" | tail -1 || true)"
    fi
    [[ -n "$last" ]] || { printf 'unknown:no-records'; return; }
    if grep -q "Could not resolve" <<<"$last"; then printf 'broken'; return; fi
    if grep -qE -- '-> *[0-9]{1,3}(\.[0-9]{1,3}){3}' <<<"$last"; then printf 'ok'; return; fi
    printf 'unknown:format'
}

heal_http() {
    local st f2 line=""
    st="$(http_state)"
    case "$st" in
        ok)       ok "OpenTDM API: резолв в порядке"; return ;;
        unknown:*) warn "OpenTDM API: состояние неизвестно (${st#unknown:}) — ничего не делаю"; return ;;
    esac

    warn "OpenTDM API не разрезолвлен — у мода выключены HTTP-функции (конфиги игроков, статистика)"
    st="$(server_state)"
    case "$st" in
        empty)  ;;
        busy:*) warn "на сервере ${st#busy:} клиент(ов) — map_restart отложен"; return ;;
        *)      warn "состояние сервера неизвестно (${st#unknown:}) — map_restart не шлю"; return ;;
    esac

    if (( DO_HEAL_DRY )); then
        info "--heal-dry: rcon map_restart не слал"
        return
    fi
    if ! server_mine; then
        warn "порт сервера слушает не процесс юнита $SERVICE — map_restart не шлю (защита от чужого сервера)"
        return
    fi

    rcon_cmd "map_restart" >/dev/null 2>&1 || { warn "rcon map_restart не прошёл (проверь rcon_password/порт)"; return; }
    sleep 8
    st="$(http_state)"
    f2="$(console_log)"
    [[ -n "$f2" ]] && line="$(grep -a 'Resolving API server' "$f2" | tail -1 || true)"
    if [[ "$st" == "ok" ]]; then
        ok "OpenTDM API восстановлен: ${line##*] }"
    else
        warn "после map_restart всё ещё $st — дело в DNS, см. README (resolvectl/netplan)"
    fi
}

mark_pending() {
    mkdir -p "$BACKUP_ROOT"
    printf '%s\t%s\t%s\n' "$(date -Is)" "$1" "${CHANGED[*]:-нет изменений}" >"$PENDING"
}

do_restart() {
    local st bin
    bin="$(command -v systemctl || echo /usr/bin/systemctl)"
    if (( RESTART_FORCE )); then
        st="force"
    else
        st="$(server_state)"
        info "состояние сервера: $st"
    fi
    case "$st" in
        busy:*)
            warn "на сервере ${st#busy:} клиент(ов) — рестарт отложен, применится когда сервер опустеет"
            mark_pending "$st"; return ;;
        unknown:*)
            warn "состояние сервера неизвестно (${st#unknown:}) — от безопасности не перезапускаю"
            mark_pending "$st"; return ;;
    esac
    if ! "$bin" list-unit-files --no-legend "$SERVICE" 2>/dev/null | grep "$SERVICE" >/dev/null; then
        warn "юнит $SERVICE не зарегистрирован — установи его, затем повторю"
        mark_pending "no-unit"; return
    fi
    if sudo -n "$bin" restart "$SERVICE" 2>/dev/null; then
        rm -f "$PENDING"
        sleep 3
        if "$bin" is-active --quiet "$SERVICE"; then ok "сервис $SERVICE перезапущен — новые .so загружены"
        else warn "$SERVICE после рестарта НЕ активно: journalctl -u $SERVICE -n 50"; fi
    else
        warn "нужны права: sudo $bin restart $SERVICE"
        warn "авто-применение включится после sudoers-исключения (см. README)"
        mark_pending "no-perms"
    fi
}

# ------------- main -------------
declare -a CHANGED=()
RELEASE_CFG_DIR=""
STAMP="$(date +%Y%m%d-%H%M%S)"
PENDING="$BACKUP_ROOT/.restart-pending"     # сюда пишется отложенный рестарт
LAST_RUN="$BACKUP_ROOT/.last-run"           # журнал запусков: таймер молча падал 4 суток подряд
WORK="$(mktemp -d "${TMPDIR:-/tmp}/update-libs.XXXXXX")"
trap 'rc=$?; mkdir -p "$BACKUP_ROOT" 2>/dev/null; printf "%s\texit=%d\tизменений=%d\n" "$(date -Is)" "$rc" "${#CHANGED[@]}" >>"$LAST_RUN"; tail -n 500 "$LAST_RUN" >"$LAST_RUN.tmp" 2>/dev/null && mv "$LAST_RUN.tmp" "$LAST_RUN"; if (( KEEP_TMP )); then info "временная папка: $WORK"; else rm -rf "$WORK"; fi' EXIT
trap 'echo; die "прервано"' INT

detect_game_dir

# Свежий клон git отдаёт .so как 0644 (в индексе mode 100644), а q2pro такие
# библиотеки грузить отказывается. Восстанавливаю exec-бит независимо от того,
# будет ли обновление.
for lib in "$GAME_DIR/$LIB_OPENTDM" "$GAME_DIR/$LIB_Q2ADMIN"; do
    if [[ -f "$lib" && ! -x "$lib" ]]; then
        chmod 0755 "$lib"; ok "exec-бит восстановлен (0755): ${lib##*/}"
    fi
done
info "репозиторий сервера: $REPO"
info "игровая папка:       $GAME_DIR"

if (( ${#RESTORE[@]} )); then do_restore; exit 0; fi

WANT_OPENTDM=0; WANT_Q2ADMIN=0
case ",$TARGETS," in
    *,all,*)       WANT_OPENTDM=1; WANT_Q2ADMIN=1 ;;
    *",opentdm,"*) WANT_OPENTDM=1 ;;&
    *",q2admin,"*) WANT_Q2ADMIN=1 ;;
esac
(( WANT_OPENTDM || WANT_Q2ADMIN )) || die "--targets принимает: opentdm, q2admin, all"

# --- 1. что предлагаем ---
OPENTDM_NEW=""
if (( WANT_OPENTDM )); then
    case "$MODE_OPENTDM" in
        file)
            [[ -f "$OPENTDM_FILE" ]] || die "нет файла: $OPENTDM_FILE"
            OPENTDM_NEW="$OPENTDM_FILE"
            ;;
        build)
            OT_REF="$(resolve_ref "$OPENTDM_REPO" "$OPENTDM_REF")"
            clone_repo "$OPENTDM_REPO" "$OT_REF" "$WORK/opentdm-src"
            OPENTDM_NEW="$(build_lib "$WORK/opentdm-src")"
            ;;
        release)
            tag=""
            [[ "$OPENTDM_REF" != auto ]] && tag="$OPENTDM_REF"
            if ! OPENTDM_NEW="$(fetch_opentdm_release "$tag")"; then
                warn "релиз недоступен — собираю OpenTDM из git"
                OT_REF="$(resolve_ref "$OPENTDM_REPO" "$OPENTDM_REF")"
                clone_repo "$OPENTDM_REPO" "$OT_REF" "$WORK/opentdm-src"
                OPENTDM_NEW="$(build_lib "$WORK/opentdm-src")"
            fi
            ;;
    esac
fi

Q2ADMIN_NEW=""
if (( WANT_Q2ADMIN )); then
    case "$MODE_Q2ADMIN" in
        file)
            [[ -f "$Q2ADMIN_FILE" ]] || die "нет файла: $Q2ADMIN_FILE"
            Q2ADMIN_NEW="$Q2ADMIN_FILE"
            ;;
        build)
            QA_REF="$(resolve_ref "$Q2ADMIN_REPO" "$Q2ADMIN_REF")"
            Q2ADMIN_HEAD="$(remote_head "$Q2ADMIN_REPO" "$QA_REF")"
            [[ -n "${Q2ADMIN_HEAD:-}" ]] || die "ref не найден: $Q2ADMIN_REPO $QA_REF"
            ;;
    esac
fi

# --- 2. план ---
printf '\n%s\n' "план:" >&2
if (( WANT_OPENTDM )); then
    printf '  %-26s %s -> %s  [%s]\n' "$LIB_OPENTDM" \
        "$(lib_version "$GAME_DIR/$LIB_OPENTDM")" "$(lib_version "$OPENTDM_NEW")" "$MODE_OPENTDM"
fi
if (( WANT_Q2ADMIN )); then
    cur="$(lib_version "$GAME_DIR/$LIB_Q2ADMIN")"
    if [[ "$MODE_Q2ADMIN" == file ]]; then
        printf '  %-26s %s -> %s  [файл]\n' "$LIB_Q2ADMIN" "$cur" "$(lib_version "$Q2ADMIN_FILE")"
    elif [[ "$(ver_tail "$cur")" == "$Q2ADMIN_HEAD" ]]; then
        printf '  %-26s %s -> уже актуальна\n' "$LIB_Q2ADMIN" "$cur"
    else
        printf '  %-26s %s -> сборка %s @ %s\n' "$LIB_Q2ADMIN" "$cur" "$QA_REF" "$Q2ADMIN_HEAD"
    fi
fi
echo

if (( DO_HEAL )); then
    printf '  %-26s %s\n' "OpenTDM API (HTTP)" "$(http_state)" >&2
fi

if (( CHECK_ONLY )); then
    info "режим --check: ничего не менялось"
    [[ -f "$LAST_RUN" ]] && info "последние запуски: $(tail -3 "$LAST_RUN" | tr '\n' ' | ')"
    exit 0
fi

if (( ! ASSUME_YES )) && [[ -t 0 ]]; then
    read -r -p "Применить? [y/N] " ans </dev/tty || ans=""
    [[ "$ans" =~ ^[Yy] ]] || die "отменено"
fi

# --- 3. применить ---
if (( WANT_OPENTDM )); then
    RELEASE_CFG_DIR="$(dirname "$OPENTDM_NEW")"   # рядом лежат server.cfg/smartmap.cfg из архива
    install_lib "$OPENTDM_NEW" "$LIB_OPENTDM" || true
fi

if (( WANT_Q2ADMIN )); then
    if [[ "$MODE_Q2ADMIN" == file ]]; then
        install_lib "$Q2ADMIN_FILE" "$LIB_Q2ADMIN" || true
    elif [[ "$(ver_tail "$cur")" == "$Q2ADMIN_HEAD" ]]; then
        ok "$LIB_Q2ADMIN: уже $cur, пересборка не нужна"
    else
        clone_repo "$Q2ADMIN_REPO" "$QA_REF" "$WORK/q2admin-src"
        qa_art="$(build_lib "$WORK/q2admin-src")"
        [[ -f "$qa_art" ]] || die "q2admin: артефакт не получен, лог: $WORK/q2admin-src/build.log (--keep-tmp)"
        install_lib "$qa_art" "$LIB_Q2ADMIN" || true
    fi
fi

echo
if (( ${#CHANGED[@]} == 0 )) && [[ ! -f "$PENDING" ]] && (( ! DO_HEAL )); then
    ok "обновлять нечего — библиотеки уже актуальны"
    exit 0
fi
if (( DO_COMMIT )); then do_commit; fi
if (( DO_PUSH )) && (( ${#CHANGED[@]} )); then do_push; fi

if (( ${#CHANGED[@]} == 0 )); then
    info "новых библиотек нет, но есть отложенный рестарт: $(cut -f1,2 "$PENDING" | tr '\t' ' ')"
fi
if (( DO_RESTART )); then do_restart
elif (( ${#CHANGED[@]} )); then warn "сервер не перезапущен — новые .so загрузятся после: sudo systemctl restart $SERVICE"; fi
if (( DO_HEAL )); then heal_http; fi
(( ${#CHANGED[@]} )) && { ok "готово: ${CHANGED[*]}"; ok "бэкапы и откат: $BACKUP_ROOT/$STAMP"; }

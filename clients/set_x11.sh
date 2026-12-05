#!/bin/bash
# set_x11.sh — переключает ученическую машину (Альт Образование) на X11:
# отключает Wayland на экране входа и в сеансах, чтобы работал Veyon.
#
# Запуск на ученической машине:
#   sudo bash set_x11.sh            — включить X11
#   sudo bash set_x11.sh --restore  — откатить изменения
#
# Display manager определяется автоматически:
#   LightDM — /etc/lightdm/lightdm.conf:
#               greeter-session=X11-вариант greeter (если установлен);
#               user-session=первый X11-сеанс;
#               сброс запомненных сеансов всех пользователей (~/.dmrc
#               и /var/lib/AccountsService/users/*);
#   GDM     — /etc/X11/gdm/custom.conf: WaylandEnable=false;
#   SDDM    — /etc/X11/sddm/sddm.conf: DisplayServer=x11; сброс LastSession.
#
# Общий шаг: wayland-сеансы переносятся из /usr/share/wayland-sessions
# в /var/backups/wayland-sessions — вариант Wayland исчезает из меню
# входа полностью. Строки конфигов, добавленные скриптом, помечены
# "# set_x11" и убираются при --restore.

MARK="# set_x11"
BACKUP_DIR="/var/backups/wayland-sessions"
WAYLAND_DIR="/usr/share/wayland-sessions"
XS_DIR="/usr/share/xsessions"

if [ "$EUID" -ne 0 ]; then
    echo "ОШИБКА: запускайте от root (sudo bash set_x11.sh)."
    exit 1
fi

MODE="run"
[ "$1" = "--restore" ] && MODE="restore"

# --- работа с конфигами ---

set_conf_line() {
    # $1 файл, $2 секция, $3 строка "параметр=значение"
    local file="$1" section="$2" line="$3" param
    param="${line%%=*}"
    if grep -qE "^[[:space:]]*${param}[[:space:]]*=" "$file"; then
        # параметр уже есть — заменяем значение
        sed -i -E "s|^[[:space:]]*${param}[[:space:]]*=.*|${line} ${MARK}|" "$file"
    elif grep -qE "^[[:space:]]*#[[:space:]]*${param}[[:space:]]*=" "$file"; then
        # параметр закомментирован — раскомментируем и задаём значение
        sed -i -E "s|^[[:space:]]*#[[:space:]]*${param}[[:space:]]*=.*|${line} ${MARK}|" "$file"
    elif grep -qE "^\[${section}\]" "$file"; then
        # секция есть — добавляем строку в её начало
        sed -i "/^\[${section}\]/a ${line} ${MARK}" "$file"
    else
        # секции нет — добавляем секцию целиком
        printf "[%s]\n%s %s\n" "$section" "$line" "$MARK" >> "$file"
    fi
}

drop_marked_lines() {
    # убираем строки, добавленные скриптом
    [ -f "$1" ] && sed -i '/# set_x11[[:space:]]*$/d' "$1"
}

# --- wayland-сеансы (общий шаг для всех менеджеров) ---

move_wayland_sessions() {
    if ls "$WAYLAND_DIR"/*.desktop >/dev/null 2>&1; then
        mkdir -p "$BACKUP_DIR"
        mv "$WAYLAND_DIR"/*.desktop "$BACKUP_DIR/"
        echo "Wayland-сеансы перенесены в $BACKUP_DIR — из меню входа они исчезли."
    else
        echo "Wayland-сеансов в $WAYLAND_DIR не найдено (уже перенесены или их нет)."
    fi
}

restore_wayland_sessions() {
    if ls "$BACKUP_DIR"/*.desktop >/dev/null 2>&1; then
        mkdir -p "$WAYLAND_DIR"
        mv "$BACKUP_DIR"/*.desktop "$WAYLAND_DIR/"
        echo "Wayland-сеансы возвращены на место."
    fi
}

# --- LightDM ---

reset_lightdm_remembered() {
    local home f
    # ~/.dmrc всех пользователей: LightDM запоминает последний сеанс там
    for home in /home/* /root; do
        if [ -f "$home/.dmrc" ]; then
            sed -i -E '/^[[:space:]]*(Session|XSession|Desktop)[[:space:]]*=/d' "$home/.dmrc"
        fi
    done
    # AccountsService: сброс выбранного сеанса у всех пользователей
    if [ -d /var/lib/AccountsService/users ]; then
        for f in /var/lib/AccountsService/users/*; do
            [ -f "$f" ] && sed -i -E '/^[[:space:]]*Session[[:space:]]*=/d' "$f"
        done
    fi
    echo "  Сброшены запомненные сеансы всех пользователей (~/.dmrc и AccountsService)."
}

lightdm_setup() {
    local CONF=/etc/lightdm/lightdm.conf
    echo "=== LightDM ==="
    # 1) Экран входа: X11-вариант greeter, если он установлен
    local GREETER=""
    if [ -d /usr/share/lightdm/xgreeters ]; then
        GREETER=$(ls /usr/share/lightdm/xgreeters/ 2>/dev/null | sed 's/\.desktop$//' | grep -- '-x11$' | head -1)
    fi
    if [ -n "$GREETER" ]; then
        echo "  Экран входа: greeter-session=$GREETER"
        set_conf_line "$CONF" "Seat*" "greeter-session=$GREETER"
    else
        echo "  Примечание: X11-вариант greeter (lightdm-kde-greeter-x11) не установлен —"
        echo "  greeter не трогаю. lightdm-gtk-greeter и подобные уже работают в X11."
    fi
    # 2) Сеанс по умолчанию — первый X11-сеанс
    local SESSION
    SESSION=$(ls "$XS_DIR" 2>/dev/null | head -1)
    if [ -n "$SESSION" ]; then
        echo "  Сеанс по умолчанию: user-session=$SESSION"
        set_conf_line "$CONF" "Seat*" "user-session=$SESSION"
    else
        echo "  ВНИМАНИЕ: не найдено ни одного X11-сеанса в $XS_DIR."
    fi
    # 3) Запомненные сеансы пользователей
    reset_lightdm_remembered
}

# --- GDM ---

gdm_setup() {
    local CONF=/etc/X11/gdm/custom.conf
    echo "=== GDM ==="
    mkdir -p /etc/X11/gdm
    [ -f "$CONF" ] || printf "[daemon]\n" > "$CONF"
    echo "  WaylandEnable=false в $CONF"
    set_conf_line "$CONF" "daemon" "WaylandEnable=false"
}

# --- SDDM ---

sddm_setup() {
    local CONF=/etc/X11/sddm/sddm.conf
    echo "=== SDDM ==="
    mkdir -p /etc/X11/sddm
    echo "  DisplayServer=x11 в $CONF"
    set_conf_line "$CONF" "General" "DisplayServer=x11"
    # сброс запомненного сеанса
    if [ -f /var/lib/sddm/state.conf ]; then
        sed -i -E '/^[[:space:]]*LastSession[[:space:]]*=/d' /var/lib/sddm/state.conf
        echo "  Сброшен запомненный сеанс (LastSession)."
    fi
}

# ===================== Режим отката =====================

if [ "$MODE" = "restore" ]; then
    echo "=== Откат изменений set_x11 ==="
    restore_wayland_sessions
    for f in /etc/lightdm/lightdm.conf /etc/X11/gdm/custom.conf /etc/X11/sddm/sddm.conf; do
        drop_marked_lines "$f"
    done
    echo "Откат выполнен. Перезагрузите машину."
    exit 0
fi

# ===================== Основной сценарий =====================

DONE=0
if [ -f /etc/lightdm/lightdm.conf ] || command -v lightdm >/dev/null 2>&1; then
    lightdm_setup; DONE=1
fi
if command -v gdm >/dev/null 2>&1 || [ -f /etc/X11/gdm/custom.conf ]; then
    gdm_setup; DONE=1
fi
if command -v sddm >/dev/null 2>&1 || [ -f /etc/X11/sddm/sddm.conf ]; then
    sddm_setup; DONE=1
fi
if [ "$DONE" -eq 0 ]; then
    echo "ОШИБКА: не найден ни один поддерживаемый display manager (LightDM, GDM, SDDM)."
    exit 2
fi

move_wayland_sessions

echo
echo "Готово. Перезагрузите машину и проверьте:"
echo "  echo \$XDG_SESSION_TYPE   (должно быть x11)"

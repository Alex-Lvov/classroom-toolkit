#!/bin/bash
# setup_clients.sh — настраивает Veyon на ученических машинах с учительского.
# По документации https://www.altlinux.org/Veyon
# («Настройка управляемых компьютеров», подраздел «В консоли»):
#   1. на учителе:   veyon-cli authkeys export teacher/public   — открытый ключ;
#                    veyon-cli config export <файл>.json        — конфигурация;
#   2. scp обоих файлов на ученическую машину;
#   3. на ученической машине (по ssh от root):
#        veyon-cli authkeys import teacher/public <файл>
#        veyon-cli config import <файл>
#        veyon-cli service start
#
# Список машин берётся из файла учёта ip_leases.txt рядом со скриптом
# (тот же файл, который заполняют assign_ip.sh / assign_ip.ps1).
#
# Режимы запуска:
#   bash setup_clients.sh              — настроить все машины из файла учёта;
#   bash setup_clients.sh --ssh        — подготовить SSH-доступ (один раз);
#   bash setup_clients.sh 192.168.10.101 [ещё адреса] — только эти машины.
#
# Для SSH-доступа по документации нужен вход по ключу: для пользователя
# (копирование файлов) и для root (импорт ключа и конфигурации). Режим --ssh
# помогает его настроить; если копировать ключ root'у автоматически не выйдет,
# скрипт напечатает ручные команды из документации.

### Настройки ###
LEASES_NAME="ip_leases.txt"        # файл учёта рядом со скриптом (на флешке)
USER_NAME="user"                   # пользователь на ученических машинах
KEY_NAME="teacher/public"          # имя ключевой пары в Veyon
KEY_FILE="teacher_public_key.pem"  # имя экспортированного ключа (как в документации)
CONFIG_FILE="veyon_config.json"    # имя файла конфигурации
SSH_TIMEOUT=5                      # секунды на подключение к машине
### ========= ###

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LEASES="$SCRIPT_DIR/$LEASES_NAME"

ssh_opts() {
    echo -o "ConnectTimeout=$SSH_TIMEOUT" -o "StrictHostKeyChecking=accept-new"
}

# --- разбираем аргументы ---
MODE="run"
TARGETS=()
if [ "$1" = "--ssh" ]; then
    MODE="ssh"
    shift
fi
for a in "$@"; do TARGETS+=("$a"); done

# --- собираем список машин из файла учёта ---
collect_targets() {
    if [ ! -f "$LEASES" ]; then
        echo "ОШИБКА: не найден файл учёта $LEASES."
        exit 3
    fi
    while IFS=, read -r IP _; do
        [ -z "$IP" ] && continue
        case "$IP" in \#*) continue ;; esac
        IP=$(echo "$IP" | tr -d ' \r')
        if echo "$IP" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
            TARGETS+=("$IP")
        else
            echo "  Пропускаю некорректную строку файла учёта: $IP"
        fi
    done < "$LEASES"
}

# =========================================================
# Режим --ssh: подготовка доступа с учителя на ученические машины
# =========================================================
if [ "$MODE" = "ssh" ]; then
    [ ${#TARGETS[@]} -eq 0 ] && collect_targets
    [ ${#TARGETS[@]} -eq 0 ] && { echo "В файле учёта нет адресов — сначала запустите раздачу IP."; exit 5; }

    # 1. SSH-ключ (как в документации: ssh-keygen -t ed25519)
    if [ ! -f "$HOME/.ssh/id_ed25519" ]; then
        echo "Генерирую SSH-ключ (ssh-keygen -t ed25519)..."
        ssh-keygen -t ed25519 || exit 1
    fi
    PUB="$HOME/.ssh/id_ed25519.pub"

    # 2. Ключ для пользователя — на все машины (пароль спросит на каждой)
    for ip in "${TARGETS[@]}"; do
        echo
        echo "==> ssh-copy-id $USER_NAME@$ip  (потребуется пароль пользователя)"
        ssh-copy-id -i "$PUB" "$USER_NAME@$ip" || echo "  Не вышло для $ip — повторите вручную."
    done

    # 3. Ключ для root. По документации это делают через su -; пробуем
    #    автоматом через sudo, при неудаче печатаем ручные команды.
    echo
    echo "Теперь копирую ключ пользователю root на каждую машину..."
    for ip in "${TARGETS[@]}"; do
        echo "==> $ip"
        if ssh -t $(ssh_opts) "$USER_NAME@$ip" \
             "sudo sh -c 'mkdir -p /root/.ssh && cat /home/$USER_NAME/.ssh/authorized_keys >> /root/.ssh/authorized_keys'" \
             >/dev/null 2>&1; then
            echo "    Готово."
        else
            echo "    Автоматически не вышло — сделайте вручную (как в документации):"
            echo "      ssh $USER_NAME@$ip"
            echo "      su -"
            echo "      mkdir -p /root/.ssh"
            echo "      cat /home/$USER_NAME/.ssh/authorized_keys >> /root/.ssh/authorized_keys"
            echo "      exit; exit"
        fi
    done

    echo
    echo "SSH-доступ настроен. Теперь запустите: sudo bash setup_clients.sh"
    exit 0
fi

# =========================================================
# Основной режим: настройка Veyon на ученических машинах
# =========================================================
if ! command -v veyon-cli >/dev/null 2>&1; then
    echo "ОШИБКА: утилита veyon-cli не найдена — установлен ли Veyon на учительском компьютере?"
    exit 2
fi

[ ${#TARGETS[@]} -eq 0 ] && collect_targets
[ ${#TARGETS[@]} -eq 0 ] && { echo "В файле учёта нет адресов — сначала запустите раздачу IP."; exit 5; }

echo "Машины для настройки: ${TARGETS[*]}"
echo

# --- 1. Экспорт ключа и конфигурации (на учителе) ---
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

echo "Экспортирую открытый ключ учителя ($KEY_NAME)..."
if ! veyon-cli authkeys export "$KEY_NAME" >/dev/null 2>&1; then
    echo "ОШИБКА: экспорт ключа не удался. Если ключевая пара teacher ещё не создана,"
    echo "откройте Veyon Configurator -> «Ключи аутентификации» -> «Создать ключевую пару»."
    exit 4
fi
if [ ! -f "$KEY_FILE" ]; then
    FOUND=$(ls *.pem 2>/dev/null | head -n1)
    [ -n "$FOUND" ] && KEY_FILE="$FOUND"
fi
if [ ! -f "$KEY_FILE" ]; then
    echo "ОШИБКА: файл ключа не найден после экспорта."
    exit 4
fi

echo "Экспортирую конфигурацию Veyon..."
if ! veyon-cli config export "$CONFIG_FILE" >/dev/null 2>&1; then
    echo "ОШИБКА: не удалось экспортировать конфигурацию Veyon."
    exit 4
fi

# --- 2. Настройка каждой машины ---
OK=0
FAIL=0
TOTAL=${#TARGETS[@]}
i=0

for ip in "${TARGETS[@]}"; do
    i=$((i+1))
    echo "[$i/$TOTAL] $ip"
    echo "    Копирую ключ и конфигурацию..."

    if ! scp -q $(ssh_opts) "$KEY_FILE" "$CONFIG_FILE" "$USER_NAME@$ip:/tmp/" 2>/dev/null; then
        echo "    ОШИБКА: не удалось скопировать файлы (нет SSH-доступа? запустите: bash $0 --ssh)."
        FAIL=$((FAIL+1))
        continue
    fi

    if ! ssh $(ssh_opts) "root@$ip" "command -v veyon-cli >/dev/null 2>&1"; then
        echo "    ОШИБКА: veyon-cli не найден — Veyon не установлен на машине $ip?"
        ssh $(ssh_opts) "root@$ip" "rm -f /tmp/$KEY_FILE /tmp/$CONFIG_FILE" >/dev/null 2>&1
        FAIL=$((FAIL+1))
        continue
    fi

    if ! ssh $(ssh_opts) "root@$ip" "veyon-cli authkeys import $KEY_NAME /tmp/$KEY_FILE >/dev/null 2>&1"; then
        echo "    ОШИБКА: импорт ключа не удался."
        FAIL=$((FAIL+1))
        continue
    fi

    if ! ssh $(ssh_opts) "root@$ip" "veyon-cli config import /tmp/$CONFIG_FILE >/dev/null 2>&1"; then
        echo "    ОШИБКА: импорт конфигурации не удался."
        FAIL=$((FAIL+1))
        continue
    fi

    if ! ssh $(ssh_opts) "root@$ip" "veyon-cli service start >/dev/null 2>&1"; then
        echo "    ОШИБКА: не удалось запустить сервис Veyon."
        FAIL=$((FAIL+1))
        continue
    fi

    ssh $(ssh_opts) "root@$ip" "rm -f /tmp/$KEY_FILE /tmp/$CONFIG_FILE" >/dev/null 2>&1
    echo "    Готово: ключ импортирован, конфигурация применена, сервис запущен."
    OK=$((OK+1))
done

echo
echo "Итог: настроено $OK из $TOTAL, с ошибками $FAIL."
echo "Проверка на ученической машине: systemctl status veyon"
echo "Дальше: sudo bash add_to_veyon.sh — компьютеры появятся в Veyon Master."
exit 0

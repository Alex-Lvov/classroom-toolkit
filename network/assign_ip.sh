#!/bin/bash
# assign_ip.sh — выдаёт статический IP из диапазона текущему Wi-Fi подключению.
# Пары "IP MAC" пишет в файл ip_leases.txt рядом со скриптом (на флешке),
# и эти адреса больше не выдаются другим компьютерам.
# Поддерживается список исключений ip_exclude.txt — адреса, уже занятые
# другими устройствами сети (принтеры, камеры, точки доступа и т.п.).
#
# Настройки читаются из файла network.conf рядом со скриптом.
# Если файла нет — используются значения по умолчанию, заданные ниже.

### Настройки по умолчанию (действуют, если нет network.conf) ###
SUBNET="192.168.10"      # подсеть
IP_START=100             # начало диапазона
IP_END=200               # конец диапазона
PREFIX=24                # маска
GATEWAY="192.168.10.1"
DNS="192.168.10.1 8.8.8.8"
PING_CHECK=1             # 1 = перед выдачей проверять, что адрес никто не занял
EXCLUDE_NAME="ip_exclude.txt"  # файл исключений рядом со скриптом
AUTO_EXCLUDE_PING=0      # 1 = автоматически добавлять найденные «живые» адреса в исключения
CONFIG_NAME="network.conf"     # имя файла конфигурации
# =====================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LEASES="$SCRIPT_DIR/ip_leases.txt"
CONFIG="$SCRIPT_DIR/$CONFIG_NAME"
HOSTNAME_NOW=$(hostname)

# --- 0. Загружаем настройки из network.conf (если файл есть) ---
if [ -f "$CONFIG" ]; then
    while IFS='=' read -r KEY VAL; do
        KEY=$(echo "$KEY" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        VAL="${VAL%%#*}"                       # срезаем комментарий после значения
        VAL=$(echo "$VAL" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        [ -z "$KEY" ] && continue
        case "$KEY" in \#*) continue ;; esac
        case "$KEY" in
            SUBNET)            SUBNET="$VAL" ;;
            IP_START)          IP_START="$VAL" ;;
            IP_END)            IP_END="$VAL" ;;
            PREFIX)            PREFIX="$VAL" ;;
            GATEWAY)           GATEWAY="$VAL" ;;
            DNS)               DNS="$VAL" ;;
            PING_CHECK)        PING_CHECK="$VAL" ;;
            EXCLUDE_NAME)      EXCLUDE_NAME="$VAL" ;;
            AUTO_EXCLUDE_PING) AUTO_EXCLUDE_PING="$VAL" ;;
        esac
    done < "$CONFIG"
    echo "Настройки загружены из $CONFIG_NAME:"
    echo "  SUBNET=$SUBNET  диапазон $IP_START-$IP_END/$PREFIX"
    echo "  GATEWAY=$GATEWAY  DNS=$DNS"
    echo "  PING_CHECK=$PING_CHECK  EXCLUDE_NAME=$EXCLUDE_NAME  AUTO_EXCLUDE_PING=$AUTO_EXCLUDE_PING"
else
    echo "Файл $CONFIG_NAME не найден — использую настройки по умолчанию из скрипта."
fi

EXCLUDE="$SCRIPT_DIR/$EXCLUDE_NAME"

# --- 1. Находим активный Wi-Fi интерфейс и его подключение ---
IFACE=$(nmcli -t -f DEVICE,TYPE,STATE device status | awk -F: '$2=="wifi" && $3=="connected"{print $1; exit}')
if [ -z "$IFACE" ]; then
    echo "ОШИБКА: нет активного Wi-Fi подключения."; exit 1
fi

CONN=$(nmcli -t -f NAME,DEVICE connection show --active | awk -F: -v d="$IFACE" '$2==d{print $1; exit}')
if [ -z "$CONN" ]; then
    echo "ОШИБКА: не нашёл активное подключение для $IFACE."; exit 1
fi

MAC=$(cat "/sys/class/net/$IFACE/address" | tr 'a-f' 'A-F')
echo "Интерфейс: $IFACE  MAC: $MAC  Подключение: $CONN"

# Отключаем рандомизацию MAC, чтобы пара IP-MAC была постоянной
nmcli connection modify "$CONN" 802-11-wireless.cloned-mac-address permanent

# --- 2. Работаем с файлами учёта (блокировка от одновременного запуска) ---
touch "$LEASES" "$EXCLUDE"
exec 9>"$LEASES.lock"
flock 9

# Нормализуем список исключений: убираем комментарии и пробелы
EXCL_TMP="/tmp/ip_exclude.$$"
awk -F'#' '{gsub(/[ \t\r]/,"",$1); if ($1 != "") print $1}' "$EXCLUDE" > "$EXCL_TMP"

# Если MAC уже учтён — просто переприменяем его IP
EXISTING=$(awk -F'[, ]' -v m="$MAC" 'tolower($2)==tolower(m){print $1; exit}' "$LEASES")
if [ -n "$EXISTING" ]; then
    NEW_IP="$EXISTING"
    echo "Для этого компьютера уже закреплён адрес $NEW_IP."
else
    NEW_IP=""
    for i in $(seq "$IP_START" "$IP_END"); do
        CAND="$SUBNET.$i"
        # пропускаем адреса, уже выданные по файлу учёта
        awk -F'[, ]' -v ip="$CAND" '$1==ip{found=1} END{exit found?0:1}' "$LEASES" && continue
        # пропускаем адреса из списка исключений
        if grep -qxF "$CAND" "$EXCL_TMP"; then
            echo "  $CAND — в списке исключений, пропускаю."
            continue
        fi
        # по желанию — проверяем, живёт ли кто-то на адресе (защита от второй флешки)
        if [ "$PING_CHECK" = "1" ]; then
            if ping -c 1 -W 1 "$CAND" >/dev/null 2>&1; then
                echo "  $CAND отвечает — пропускаю."
                # по желанию: сразу заносим «живой» адрес в список исключений
                if [ "$AUTO_EXCLUDE_PING" = "1" ]; then
                    echo "$CAND # авто: найден живым $(date '+%Y-%m-%d %H:%M')" >> "$EXCLUDE"
                    echo "$CAND" >> "$EXCL_TMP"
                    echo "    -> добавлен в $EXCLUDE_NAME"
                fi
                continue
            fi
        fi
        NEW_IP="$CAND"
        break
    done
fi

rm -f "$EXCL_TMP"

if [ -z "$NEW_IP" ]; then
    echo "ОШИБКА: в диапазоне $SUBNET.$IP_START–$IP_END не осталось свободных адресов."; exit 2
fi

# --- 3. Назначаем адрес ---
nmcli connection modify "$CONN" \
    ipv4.method manual \
    ipv4.addresses "$NEW_IP/$PREFIX" \
    ipv4.gateway "$GATEWAY" \
    ipv4.dns "$DNS"

if ! nmcli connection up "$CONN" >/dev/null 2>&1; then
    echo "ОШИБКА: не удалось применить $NEW_IP к $CONN."; exit 3
fi

sleep 2
if ip -4 addr show dev "$IFACE" | grep -q "$NEW_IP/"; then
    if [ -z "$EXISTING" ]; then
        echo "$NEW_IP,$MAC,$HOSTNAME_NOW,$(date '+%Y-%m-%d %H:%M')" >> "$LEASES"
        echo "Готово: закреплён $NEW_IP за $MAC (записано в ip_leases.txt)."
    else
        echo "Готово: адрес $NEW_IP переприменён."
    fi
else
    echo "ОШИБКА: адрес $NEW_IP не появился на $IFACE — в файл учёта ничего не пишу."
    exit 4
fi

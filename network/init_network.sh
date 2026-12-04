#!/bin/bash
# init_network.sh — готовит файлы учёта для assign_ip.sh:
#   ip_leases.txt  — файл учёта розданных адресов (создаётся, только если его нет);
#   ip_exclude.txt — список исключений + ping-обход диапазона (дополняется).
# Существующие файлы не перезаписываются; розданные адреса в исключения не попадают.

### Настройки по умолчанию (переопределяются network.conf) ###
SUBNET="192.168.10"
IP_START=100
IP_END=200
PING_CHECK=1
EXCLUDE_NAME="ip_exclude.txt"
CONFIG_NAME="network.conf"
# =====================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LEASES="$SCRIPT_DIR/ip_leases.txt"
CONFIG="$SCRIPT_DIR/$CONFIG_NAME"
NOW=$(date '+%Y-%m-%d %H:%M')

# --- 1. Загружаем network.conf (если файл есть) ---
if [ -f "$CONFIG" ]; then
    while IFS='=' read -r KEY VAL; do
        KEY=$(echo "$KEY" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        VAL="${VAL%%#*}"
        VAL=$(echo "$VAL" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        [ -z "$KEY" ] && continue
        case "$KEY" in \#*) continue ;; esac
        case "$KEY" in
            SUBNET)       SUBNET="$VAL" ;;
            IP_START)     IP_START="$VAL" ;;
            IP_END)       IP_END="$VAL" ;;
            PING_CHECK)   PING_CHECK="$VAL" ;;
            EXCLUDE_NAME) EXCLUDE_NAME="$VAL" ;;
        esac
    done < "$CONFIG"
    echo "Настройки загружены из $CONFIG_NAME: SUBNET=$SUBNET диапазон $IP_START-$IP_END"
else
    echo "Файл $CONFIG_NAME не найден — использую настройки по умолчанию из скрипта."
fi

EXCLUDE="$SCRIPT_DIR/$EXCLUDE_NAME"

# --- 2. ip_leases.txt: создаём только если его ещё нет ---
if [ ! -f "$LEASES" ]; then
    cat > "$LEASES" <<EOF
# Файл учёта розданных IP. Формат: IP,MAC,имя_хоста,дата
# Заполняется скриптами assign_ip.sh (Linux) и assign_ip.ps1 (Windows).
# Строки, начинающиеся с #, и пустые строки игнорируются.
EOF
    echo "Создан файл $LEASES."
else
    echo "Файл $LEASES уже существует — не трогаю."
fi

# --- 3. ip_exclude.txt: создаём при необходимости и дополняем ping-обходом ---
touch "$EXCLUDE"

# Нормализуем текущий список исключений (без комментариев и пробелов)
EXCL_TMP="/tmp/ip_exclude.$$"
awk -F'#' '{gsub(/[ \t\r]/,"",$1); if ($1 != "") print $1}' "$EXCLUDE" > "$EXCL_TMP"

echo "Проверяю диапазон $SUBNET.$IP_START-$IP_END (ping-обход) — это может занять пару минут..."
FOUND=0
for i in $(seq "$IP_START" "$IP_END"); do
    CAND="$SUBNET.$i"
    # адреса, уже розданные по файлу учёта, в исключения не заносим
    awk -F'[, ]' -v ip="$CAND" '$1==ip{found=1} END{exit found?0:1}' "$LEASES" && continue
    # уже есть в исключениях — не дублируем
    grep -qxF "$CAND" "$EXCL_TMP" && continue
    if [ "$PING_CHECK" = "1" ]; then
        if ping -c 1 -W 1 "$CAND" >/dev/null 2>&1; then
            echo "$CAND # авто: найден живым $NOW" >> "$EXCLUDE"
            echo "$CAND" >> "$EXCL_TMP"
            FOUND=$((FOUND+1))
        fi
    fi
done

rm -f "$EXCL_TMP"
echo "Готово: в $EXCLUDE_NAME добавлено новых адресов: $FOUND."
echo "Не забудьте вручную дописать в исключения выключенные сейчас устройства (принтеры, камеры)."

#!/bin/bash
# add_to_veyon.sh — добавляет компьютеры из файла учёта ip_leases.txt в Veyon.
# Запускается на УЧИТЕЛЬСКОМ компьютере (Альт Образование).
# Адреса, уже присутствующие в Veyon, пропускаются: существующий список
# не удаляется и не перезаписывается.

# ===================== НАСТРОЙКИ =====================
LEASES_NAME="ip_leases.txt"   # файл учёта рядом со скриптом (на флешке)
LOCATION="Класс"              # название местоположения в Veyon
# =====================================================

# --- 1. Проверка окружения ---
if [ "$EUID" -ne 0 ]; then
    echo "ОШИБКА: запускайте от root (sudo bash add_to_veyon.sh)."
    exit 1
fi

if ! command -v veyon-cli >/dev/null 2>&1; then
    echo "ОШИБКА: утилита veyon-cli не найдена — установлен ли Veyon?"
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LEASES="$SCRIPT_DIR/$LEASES_NAME"

if [ ! -f "$LEASES" ]; then
    echo "ОШИБКА: не найден файл учёта $LEASES."
    exit 3
fi

# --- 2. Снимок текущих адресов Veyon (только чтение каталога) ---
SNAPSHOT="/tmp/veyon_snapshot.$$.txt"
if ! veyon-cli networkobjects export "$SNAPSHOT" format "%host%" >/dev/null 2>&1; then
    echo "ОШИБКА: не удалось получить выгрузку объектов Veyon."
    exit 4
fi

is_added() {
    # IP уже есть в каталоге Veyon?
    grep -qxF "$1" "$SNAPSHOT"
}

# --- 3. Создаём местоположение, если его ещё нет ---
if ! veyon-cli networkobjects list | grep -q "Location.*$LOCATION"; then
    veyon-cli networkobjects add location "$LOCATION" >/dev/null 2>&1 \
        && echo "Создано местоположение: $LOCATION"
fi

# --- 4. Обходим файл учёта ---
ADDED=0
SKIPPED=0
BAD=0

while IFS=, read -r IP MAC HOST _; do
    # пустые строки и комментарии
    [ -z "$IP" ] && continue
    case "$IP" in \#*) continue ;; esac

    IP=$(echo "$IP" | tr -d ' \r')
    MAC=$(echo "$MAC" | tr -d ' \r')

    # проверка корректности строки
    if ! echo "$IP" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || [ -z "$MAC" ]; then
        echo "  Проблемная строка пропущена: $IP,$MAC"
        BAD=$((BAD+1))
        continue
    fi

    # --- проверка «добавлен или нет»: IP уже в каталоге Veyon? ---
    if is_added "$IP"; then
        echo "  Пропуск: $IP уже добавлен."
        SKIPPED=$((SKIPPED+1))
        continue
    fi

    # имя компьютера: из файла учёта или по последнему октету адреса
    if [ -z "$HOST" ]; then
        HOST="PC-$(echo "$IP" | awk -F. '{print $4}')"
    fi

    if veyon-cli networkobjects add computer "$HOST" "$IP" "$MAC" "$LOCATION" >/dev/null 2>&1; then
        echo "  Добавлен: $HOST ($IP, $MAC) -> $LOCATION"
        ADDED=$((ADDED+1))
    else
        echo "  ОШИБКА добавления: $HOST ($IP)"
    fi
done < "$LEASES"

rm -f "$SNAPSHOT"

echo
echo "Итог: добавлено $ADDED, пропущено (уже были) $SKIPPED, проблемных строк $BAD."
echo "Проверить: veyon-cli networkobjects list"
exit 0

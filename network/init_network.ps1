# init_network.ps1 — готовит файлы учёта для assign_ip.ps1:
#   ip_leases.txt  — файл учёта розданных адресов (создаётся, только если его нет);
#   ip_exclude.txt — список исключений + ping-обход диапазона (дополняется).
# Запуск от имени администратора:
#   powershell -ExecutionPolicy Bypass -File D:\init_network.ps1

# ===================== НАСТРОЙКИ ПО УМОЛЧАНИЮ =====================
$SUBNET       = "192.168.10"
$IP_START     = 100
$IP_END       = 200
$EXCLUDE_NAME = "ip_exclude.txt"
$CONFIG_NAME  = "network.conf"
# ==================================================================

# --- 0. Требуем права администратора ---
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "ОШИБКА: скрипт нужно запускать от имени администратора." -ForegroundColor Red
    exit 1
}

$Leases = Join-Path $PSScriptRoot "ip_leases.txt"
$Config = Join-Path $PSScriptRoot $CONFIG_NAME

# --- 1. Загружаем network.conf (если файл есть) ---
if (Test-Path $Config) {
    foreach ($line in (Get-Content $Config -Encoding UTF8)) {
        $t = ($line -split '#', 2)[0].Trim()
        if (-not $t) { continue }
        $kv = $t -split '=', 2
        if ($kv.Count -ne 2) { continue }
        $k = $kv[0].Trim().ToUpper()
        $v = $kv[1].Trim()
        switch ($k) {
            'SUBNET'       { $SUBNET = $v }
            'IP_START'     { $IP_START = [int]$v }
            'IP_END'       { $IP_END = [int]$v }
            'EXCLUDE_NAME' { $EXCLUDE_NAME = $v }
        }
    }
    Write-Host "Настройки загружены из $CONFIG_NAME: SUBNET=$SUBNET диапазон $IP_START-$IP_END"
} else {
    Write-Host "Файл $CONFIG_NAME не найден — использую настройки по умолчанию из скрипта."
}

$Exclude = Join-Path $PSScriptRoot $EXCLUDE_NAME
$Now = Get-Date -Format 'yyyy-MM-dd HH:mm'

# --- 2. ip_leases.txt: создаём только если его ещё нет ---
if (-not (Test-Path $Leases)) {
    @(
        '# Файл учёта розданных IP. Формат: IP,MAC,имя_хоста,дата',
        '# Заполняется скриптами assign_ip.sh (Linux) и assign_ip.ps1 (Windows).',
        '# Строки, начинающиеся с #, и пустые строки игнорируются.'
    ) | Set-Content -Path $Leases -Encoding UTF8
    Write-Host "Создан файл $Leases."
} else {
    Write-Host "Файл $Leases уже существует — не трогаю."
}

# --- 3. ip_exclude.txt: создаём при необходимости и дополняем ping-обходом ---
if (-not (Test-Path $Exclude)) { New-Item -Path $Exclude -ItemType File | Out-Null }

# Адреса, уже розданные по файлу учёта, в исключения не заносим
$leasedIPs = @()
foreach ($line in (Get-Content $Leases -Encoding UTF8)) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    if ($line.TrimStart().StartsWith('#'))   { continue }
    $leasedIPs += (($line -split ',')[0]).Trim()
}

# Уже имеющиеся исключения (без комментариев) — чтобы не дублировать
$existingExcl = @()
foreach ($line in (Get-Content $Exclude -Encoding UTF8)) {
    $t = ($line -split '#', 2)[0].Trim()
    if ($t) { $existingExcl += $t }
}

Write-Host "Проверяю диапазон $SUBNET.$IP_START-$IP_END (ping-обход) — это займёт несколько секунд..."

# Асинхронный ping: совместимо с PowerShell 5.1 и быстро
$alive = @()
$tasks = @()
$pinger = New-Object System.Net.NetworkInformation.Ping
foreach ($i in ($IP_START..$IP_END)) {
    $Cand = "$SUBNET.$i"
    if ($leasedIPs -contains $Cand)     { continue }
    if ($existingExcl -contains $Cand)  { continue }
    $tasks += @{ IP = $Cand; Task = $pinger.SendPingAsync($Cand, 1000) }
}
[System.Threading.Tasks.Task]::WaitAll(@($tasks | ForEach-Object { $_.Task }), 5000) | Out-Null
foreach ($t in $tasks) {
    if ($t.Task.Status -eq 'RanToCompletion' -and $t.Task.Result.Status -eq 'Success') {
        $alive += $t.IP
    }
}

$added = 0
foreach ($ip in $alive) {
    Add-Content -Path $Exclude -Value "$ip # авто: найден живым $Now" -Encoding UTF8
    $added++
}

Write-Host "Готово: в $EXCLUDE_NAME добавлено новых адресов: $added."
Write-Host "Не забудьте вручную дописать в исключения выключенные сейчас устройства (принтеры, камеры)."

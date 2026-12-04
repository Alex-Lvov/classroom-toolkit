<#
.SYNOPSIS
    assign_ip.ps1 — присваивает статический IP Wi-Fi-адаптеру по файлу учёта «IP, MAC».

.DESCRIPTION
    Работает в паре с Linux-скриптом assign_ip.sh: использует тот же файл
    учёта ip_leases.txt и тот же файл конфигурации network.conf.

    Если ip_leases.txt уже существует (адреса раздавались, например, в Linux),
    скрипт ищет MAC этого компьютера среди уже розданных адресов: найден —
    применяется ТОТ ЖЕ адрес. Если MAC в файле нет или файла нет вовсе —
    выдаётся свободный адрес из диапазона (логика та же, что в Linux-версии),
    а запись дописывается в общий файл учёта.

.NOTES
    Запуск (от имени администратора):
        powershell -ExecutionPolicy Bypass -File D:\assign_ip.ps1
    Файлы ip_leases.txt, network.conf и ip_exclude.txt должны лежать рядом
    со скриптом (на флешке). Windows 10/11 с Wi-Fi адаптером.
#>

# ===================== НАСТРОЙКИ ПО УМОЛЧАНИЮ =====================
# Действуют, если рядом со скриптом нет файла network.conf
$SUBNET      = "192.168.10"       # подсеть
$IP_START    = 100                # начало диапазона
$IP_END      = 200                # конец диапазона
$PREFIX      = 24                 # маска подсети
$GATEWAY     = "192.168.10.1"     # шлюз
$DNS         = @("192.168.10.1", "8.8.8.8")  # DNS-серверы
$AUTO_ASSIGN = $true              # выдавать новый адрес, если MAC не найден в файле
$PING_CHECK  = $true              # проверять ping, прежде чем выдать свободный адрес
$EXCLUDE_NAME      = "ip_exclude.txt"   # файл списка исключений
$AUTO_EXCLUDE_PING = $false             # заносить «живые» адреса в исключения автоматически
$CONFIG_NAME       = "network.conf"     # имя файла конфигурации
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

# --- 1. Загружаем настройки из network.conf (если файл есть) ---
if (Test-Path $Config) {
    foreach ($line in (Get-Content $Config -Encoding UTF8)) {
        $t = ($line -split '#', 2)[0].Trim()
        if (-not $t) { continue }
        $kv = $t -split '=', 2
        if ($kv.Count -ne 2) { continue }
        $k = $kv[0].Trim().ToUpper()
        $v = $kv[1].Trim()
        switch ($k) {
            'SUBNET'            { $SUBNET = $v }
            'IP_START'          { $IP_START = [int]$v }
            'IP_END'            { $IP_END = [int]$v }
            'PREFIX'            { $PREFIX = [int]$v }
            'GATEWAY'           { $GATEWAY = $v }
            'DNS'               { $DNS = @($v -split '\s+' | Where-Object { $_ }) }
            'PING_CHECK'        { $PING_CHECK = ($v -in '1','true') }
            'EXCLUDE_NAME'      { $EXCLUDE_NAME = $v }
            'AUTO_EXCLUDE_PING' { $AUTO_EXCLUDE_PING = ($v -in '1','true') }
            'AUTO_ASSIGN'       { $AUTO_ASSIGN = ($v -in '1','true') }
        }
    }
    Write-Host "Настройки загружены из $CONFIG_NAME:"
    Write-Host "  SUBNET=$SUBNET  диапазон $IP_START-$IP_END/$PREFIX"
    Write-Host "  GATEWAY=$GATEWAY  DNS=$($DNS -join ' ')"
    Write-Host "  PING_CHECK=$PING_CHECK  EXCLUDE_NAME=$EXCLUDE_NAME  AUTO_EXCLUDE_PING=$AUTO_EXCLUDE_PING  AUTO_ASSIGN=$AUTO_ASSIGN"
} else {
    Write-Host "Файл $CONFIG_NAME не найден — использую настройки по умолчанию из скрипта."
}

$Exclude = Join-Path $PSScriptRoot $EXCLUDE_NAME

# --- 2. Ищем активный Wi-Fi адаптер ---
$Adapter = Get-NetAdapter -InterfaceDescription "*Wi-Fi*","*Беспровод*","*Wireless*","*WLAN*" |
    Where-Object Status -eq "Up" |
    Sort-Object -Property Speed -Descending |
    Select-Object -First 1
if (-not $Adapter) {
    Write-Host "ОШИБКА: не найден активный Wi-Fi адаптер." -ForegroundColor Red
    exit 2
}
$MAC = $Adapter.MacAddress                      # формат Windows: AA-BB-CC-DD-EE-FF
Write-Host ("Адаптер: {0}  MAC: {1}" -f $Adapter.InterfaceDescription, $MAC)

# --- 3. Читаем файл учёта и ищем закреплённый за этим MAC адрес ---
function Test-MacEqual([string]$a, [string]$b) {
    # MAC сравниваем без разделителей и регистра: A4:5E... == A4-5E...
    $na = ($a -replace '[-:]', '').ToUpper()
    $nb = ($b -replace '[-:]', '').ToUpper()
    return ($na -eq $nb)
}

$LeaseRows = @()
if (Test-Path $Leases) {
    foreach ($line in (Get-Content $Leases -Encoding UTF8)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line.TrimStart().StartsWith('#')) { continue }
        $p = $line -split ','
        if ($p.Count -ge 2) {
            $h = ''
            if ($p.Count -ge 3) { $h = $p[2].Trim() }
            $LeaseRows += [pscustomobject]@{ IP = $p[0].Trim(); MAC = $p[1].Trim(); HostName = $h }
        }
    }
}

$Existing = $LeaseRows | Where-Object { Test-MacEqual $_.MAC $MAC } | Select-Object -First 1

$NewIP = $null
if ($Existing) {
    $NewIP = $Existing.IP
    Write-Host "Для этого компьютера закреплён адрес $NewIP."
} elseif ($AUTO_ASSIGN) {
    # Перебираем диапазон: занятые по файлу учёта, исключения и «живые» пропускаем
    $ExcludeIPs = @()
    if (Test-Path $Exclude) {
        foreach ($line in (Get-Content $Exclude -Encoding UTF8)) {
            $t = ($line -split '#', 2)[0].Trim()
            if ($t) { $ExcludeIPs += $t }
        }
    }

    function Test-HostAlive([string]$ip) {
        # Работает и в PowerShell 5.1, и в 7.x
        $p = New-Object System.Net.NetworkInformation.Ping
        try {
            return ($p.Send($ip, 1000).Status -eq [System.Net.NetworkInformation.IPStatus]::Success)
        } catch {
            return $false
        } finally {
            $p.Dispose()
        }
    }

    foreach ($i in ($IP_START..$IP_END)) {
        $Cand = "$SUBNET.$i"
        if ($LeaseRows | Where-Object { $_.IP -eq $Cand }) { continue }
        if ($ExcludeIPs -contains $Cand) {
            Write-Host "  $Cand — в списке исключений, пропускаю."
            continue
        }
        if ($PING_CHECK -and (Test-HostAlive $Cand)) {
            Write-Host "  $Cand отвечает — пропускаю."
            if ($AUTO_EXCLUDE_PING) {
                Add-Content -Path $Exclude -Encoding UTF8 -Value ("{0} # авто: найден живым {1}" -f $Cand, (Get-Date -Format 'yyyy-MM-dd HH:mm'))
                $ExcludeIPs += $Cand
                Write-Host "    -> добавлен в $EXCLUDE_NAME"
            }
            continue
        }
        $NewIP = $Cand
        break
    }
    if (-not $NewIP) {
        Write-Host ("ОШИБКА: в диапазоне {0}.{1}-{2} нет свободных адресов." -f $SUBNET, $IP_START, $IP_END) -ForegroundColor Red
        exit 3
    }
    Write-Host "Выбран свободный адрес: $NewIP"
} else {
    Write-Host "ОШИБКА: MAC $MAC не найден в файле учёта, а авто-выдача отключена (AUTO_ASSIGN = false)." -ForegroundColor Red
    exit 4
}

# --- 4. Напоминание про рандомизацию MAC ---
# Надёжно отключается вручную: Параметры -> Сеть и Интернет -> Wi-Fi ->
# «Случайные аппаратные адреса» -> Выкл. Без этого пара IP-MAC может «поплыть».

# --- 5. Назначаем адрес ---
try {
    # Убираем прежние IPv4-адреса и шлюз по умолчанию на адаптере,
    # иначе New-NetIPAddress упадёт с «адрес уже используется»
    Get-NetIPAddress -InterfaceIndex $Adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetRoute -InterfaceIndex $Adapter.ifIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

    New-NetIPAddress -InterfaceIndex $Adapter.ifIndex -IPAddress $NewIP -PrefixLength $PREFIX -DefaultGateway $GATEWAY -ErrorAction Stop | Out-Null
    Set-DnsClientServerAddress -InterfaceIndex $Adapter.ifIndex -ServerAddresses $DNS -ErrorAction Stop
} catch {
    Write-Host ("ОШИБКА: не удалось применить {0}: {1}" -f $NewIP, $_.Exception.Message) -ForegroundColor Red
    exit 5
}

Start-Sleep -Seconds 2
$Applied = Get-NetIPAddress -InterfaceIndex $Adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -eq $NewIP }

if ($Applied) {
    if (-not $Existing) {
        Add-Content -Path $Leases -Encoding UTF8 -Value ("{0},{1},{2},{3}" -f $NewIP, $MAC, $env:COMPUTERNAME, (Get-Date -Format 'yyyy-MM-dd HH:mm'))
        Write-Host "Готово: закреплён $NewIP за $MAC (записано в ip_leases.txt)."
    } else {
        Write-Host "Готово: адрес $NewIP переприменён."
    }
} else {
    Write-Host "ОШИБКА: адрес $NewIP не появился на адаптере — запись в файл учёта не сделана." -ForegroundColor Red
    exit 6
}

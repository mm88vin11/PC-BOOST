#Requires -Version 5.1
<#
    PC-Boost — оптимизация Windows под игры для ASUS Vivobook 15 X1504MA
    (Intel Core 5 315, встроенная графика Intel, 16 ГБ DDR5, SSD 512 ГБ).

    Все изменения записываются в %ProgramData%\PC-Boost\backup.json
    и полностью откатываются пунктом меню «Откатить всё».
#>
param([string]$Mode = '')

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------- админ-права
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $argsList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    if ($Mode) { $argsList += " -Mode $Mode" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argsList
    exit
}

try { $Host.UI.RawUI.WindowTitle = 'PC-Boost' } catch {}
try { Get-ChildItem -LiteralPath $PSScriptRoot -File | Unblock-File -ErrorAction SilentlyContinue } catch {}

$DataDir    = Join-Path $env:ProgramData 'PC-Boost'
$BackupFile = Join-Path $DataDir 'backup.json'
New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
$LogFile = Join-Path $DataDir ('log-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date))
try { Start-Transcript -Path $LogFile -Force | Out-Null } catch {}

$GameExes = @('GTA5.exe', 'GTA5_Enhanced.exe', 'PlayGTAV.exe')
$script:GtaFolders    = @()
$script:DriverProblem = $false

# ---------------------------------------------------------------- вывод
function Title($t) { Write-Host ''; Write-Host ('=' * 64) -ForegroundColor DarkCyan; Write-Host "  $t" -ForegroundColor Cyan; Write-Host ('=' * 64) -ForegroundColor DarkCyan }
function Ok($t)    { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Info($t)  { Write-Host "  [i]    $t" -ForegroundColor Gray }
function Warn($t)  { Write-Host "  [!]    $t" -ForegroundColor Yellow }
function Bad($t)   { Write-Host "  [X]    $t" -ForegroundColor Red }

function Ask([string]$q, [bool]$default = $true) {
    $hint = if ($default) { '[Д/н]' } else { '[д/Н]' }
    $a = Read-Host "  $q $hint"
    if ([string]::IsNullOrWhiteSpace($a)) { return $default }
    return ($a.Trim().ToLower() -in @('д', 'да', 'y', 'yes', 'l'))   # 'l' = «д» в англ. раскладке
}

# ---------------------------------------------------------------- бэкап
function Load-Store {
    $s = @{ Registry = [ordered]@{}; Misc = [ordered]@{} }
    if (Test-Path $BackupFile) {
        try {
            $o = Get-Content $BackupFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($o.Registry) { foreach ($p in $o.Registry.PSObject.Properties) { $s.Registry[$p.Name] = $p.Value } }
            if ($o.Misc)     { foreach ($p in $o.Misc.PSObject.Properties)     { $s.Misc[$p.Name]     = $p.Value } }
        } catch { Warn "Не удалось прочитать $BackupFile : $_" }
    }
    return $s
}
function Save-Store { $script:Store | ConvertTo-Json -Depth 6 | Set-Content -Path $BackupFile -Encoding UTF8 }

$script:Store = Load-Store

function Set-Reg {
    param([string]$Path, [string]$Name, $Value, [ValidateSet('DWord', 'String', 'QWord', 'Binary')][string]$Type = 'DWord')
    $id = "$Path|$Name"
    if (-not $script:Store.Registry.Contains($id)) {
        $exists = $false; $old = $null; $kind = $null
        try {
            $key = Get-Item -LiteralPath $Path -ErrorAction Stop
            if ($key.GetValueNames() -contains $Name) {
                $exists = $true
                $old    = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
                $kind   = $key.GetValueKind($Name).ToString()
                if ($old -is [byte[]]) { $old = @($old | ForEach-Object { [int]$_ }) }
            }
        } catch {}
        $script:Store.Registry[$id] = [ordered]@{ Path = $Path; Name = $Name; Exists = $exists; Value = $old; Kind = $kind }
    }
    try {
        if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
        return $true
    } catch { Warn "Не удалось записать $Path\$Name : $($_.Exception.Message)"; return $false }
}

# ---------------------------------------------------------------- поиск GTA
function Find-GtaFolders {
    $found = New-Object System.Collections.Generic.List[string]
    $cands = New-Object System.Collections.Generic.List[string]

    # Steam
    $steam = $null
    try { $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction Stop).SteamPath } catch {}
    if ($steam) {
        $libs = @($steam)
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path $vdf) {
            foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace '\\\\', '\') }
        }
        foreach ($l in $libs) {
            $cands.Add((Join-Path $l 'steamapps\common\Grand Theft Auto V'))
            $cands.Add((Join-Path $l 'steamapps\common\Grand Theft Auto V Enhanced'))
            $cands.Add((Join-Path $l 'steamapps\common\Grand Theft Auto V Legacy'))
        }
    }
    # Rockstar Launcher
    foreach ($k in 'HKLM:\SOFTWARE\WOW6432Node\Rockstar Games\Grand Theft Auto V', 'HKLM:\SOFTWARE\WOW6432Node\Rockstar Games\GTAV Enhanced',
                   'HKLM:\SOFTWARE\Rockstar Games\Grand Theft Auto V') {
        try { $p = (Get-ItemProperty $k -ErrorAction Stop).InstallFolder; if ($p) { $cands.Add($p) } } catch {}
    }
    # Epic и типовые папки на всех дисках
    foreach ($d in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Z]:\\$' })) {
        foreach ($sub in 'Program Files\Epic Games\GTAV', 'Program Files\Epic Games\GTAVEnhanced', 'Program Files\Rockstar Games\Grand Theft Auto V',
                         'Program Files\Rockstar Games\Grand Theft Auto V Enhanced', 'Games\Grand Theft Auto V', 'Games\GTA V', 'Games\GTA5') {
            $cands.Add((Join-Path $d.Root $sub))
        }
    }
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath $c)) {
            foreach ($e in $GameExes) {
                if (Test-Path -LiteralPath (Join-Path $c $e)) {
                    $full = (Resolve-Path -LiteralPath $c).Path
                    if (-not $found.Contains($full)) { $found.Add($full) }
                    break
                }
            }
        }
    }
    return $found
}

# ================================================================ ДИАГНОСТИКА
function Show-Diagnostics {
    Title 'Диагностика системы'
    $os  = Get-CimInstance Win32_OperatingSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    Info "Windows : $($os.Caption) (сборка $($os.BuildNumber))"
    Info "CPU     : $($cpu.Name.Trim()) — ядер $($cpu.NumberOfCores), потоков $($cpu.NumberOfLogicalProcessors)"

    # --- Видеодрайвер
    $script:DriverProblem = $false
    foreach ($g in Get-CimInstance Win32_VideoController) {
        $date = $null
        try { $date = [datetime]$g.DriverDate } catch {}
        $ds = if ($date) { $date.ToString('yyyy-MM-dd') } else { '?' }
        Info "GPU     : $($g.Name) — драйвер $($g.DriverVersion) от $ds"
        if ($g.Name -match 'Basic Display|Базовый видеоадаптер|Basic Render') {
            Bad 'Видеодрайвер НЕ установлен (стоит стандартный драйвер Microsoft). Это главная причина низкого FPS!'
            $script:DriverProblem = $true
        } elseif ($date -and $date -lt (Get-Date).AddDays(-180)) {
            Warn 'Драйвер графики старше 6 месяцев — для новых процессоров Intel свежий драйвер даёт заметный прирост.'
            $script:DriverProblem = $true
        }
    }

    # --- Память
    $mods = @(Get-CimInstance Win32_PhysicalMemory)
    $total = [math]::Round(($mods | Measure-Object Capacity -Sum).Sum / 1GB)
    $speed = ($mods | Select-Object -First 1).ConfiguredClockSpeed
    Info "RAM     : $total ГБ, модулей: $($mods.Count), частота: $speed МТ/с"
    foreach ($m in $mods) { Info ("          - {0} ГБ  [{1}]" -f [math]::Round($m.Capacity / 1GB), $m.DeviceLocator) }
    if ($mods.Count -eq 1) {
        Warn 'Похоже, память работает в ОДНОКАНАЛЬНОМ режиме. Для встроенной графики это минус 20-40% FPS.'
        Warn 'Если в ноутбуке есть свободный слот SO-DIMM — поставьте вторую планку DDR5 того же объёма и частоты.'
    }

    # --- Питание
    Add-Type -AssemblyName System.Windows.Forms
    $ps = [System.Windows.Forms.SystemInformation]::PowerStatus
    if ($ps.PowerLineStatus -eq 'Online') { Ok 'Ноутбук работает от сети.' }
    else { Warn 'Ноутбук работает ОТ БАТАРЕИ — встроенная графика урезает частоты. Играйте только с зарядкой!' }

    # --- Диск
    $c = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
    $free = [math]::Round($c.FreeSpace / 1GB)
    if ($free -lt 30) { Warn "На диске C: свободно всего $free ГБ (желательно 30+ ГБ)." } else { Info "Диск C: свободно $free ГБ" }

    # --- VBS / Целостность памяти
    try {
        $dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
        if ($dg.SecurityServicesRunning -contains 2) { Info 'Целостность памяти (HVCI): ВКЛЮЧЕНА' } else { Info 'Целостность памяти (HVCI): выключена' }
    } catch {}

    # --- Автозагрузка
    $startup = @(Get-CimInstance Win32_StartupCommand | Select-Object -ExpandProperty Name -Unique)
    if ($startup.Count) { Info ("Автозагрузка ({0}): {1}" -f $startup.Count, ($startup -join ', ')) }

    # --- GTA
    $script:GtaFolders = @(Find-GtaFolders)
    if ($script:GtaFolders.Count) { foreach ($f in $script:GtaFolders) { Ok "Найдена GTA V: $f" } }
    else { Info 'Папка GTA V автоматически не найдена (это не страшно — основные твики работают и без неё).' }
}

# ================================================================ ТОЧКА ВОССТАНОВЛЕНИЯ
function New-RestorePointSafe {
    Title 'Точка восстановления Windows'
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0 | Out-Null
        Checkpoint-Computer -Description 'PC-Boost (до оптимизации)' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        Ok 'Точка восстановления создана.'
    } catch { Warn "Точку восстановления создать не удалось: $($_.Exception.Message). Откат всё равно доступен через меню PC-Boost." }
}

# ================================================================ ПИТАНИЕ
function Optimize-Power {
    Title 'Электропитание: максимальная производительность'
    $guidRx = '[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}'
    if (-not $script:Store.Misc.Contains('OrigPowerScheme')) {
        $script:Store.Misc['OrigPowerScheme'] = [regex]::Match((powercfg /getactivescheme | Out-String), $guidRx).Value
    }
    $list = powercfg /list | Out-String
    $target = $null
    if ($script:Store.Misc.Contains('CreatedPowerScheme') -and $list -match $script:Store.Misc['CreatedPowerScheme']) {
        $target = $script:Store.Misc['CreatedPowerScheme']
    } else {
        $out = powercfg -duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 2>&1 | Out-String   # «Максимальная производительность»
        $g = [regex]::Match($out, $guidRx).Value
        if ($g -and $g -ne 'e9a42b02-d5df-448d-aa00-03f14749eb61') {
            $target = $g
            $script:Store.Misc['CreatedPowerScheme'] = $g
            powercfg -changename $g 'PC-Boost Ultimate' 'Создано PC-Boost' | Out-Null
        }
    }
    if ($target) {
        powercfg /setactive $target 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Ok 'Включена схема «Максимальная производительность» (PC-Boost Ultimate).' } else { $target = $null }
    }
    if (-not $target) {
        powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Ok 'Включена схема «Высокая производительность».' }
        else { Info 'Ноутбук использует Modern Standby — доступна только схема «Сбалансированная», используем режим питания «Макс. производительность».' }
    }
    # Режим питания Windows 11 («Наилучшая производительность»)
    powercfg /overlaysetactive ded574b5-45a0-4f42-8737-46345c09c238 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { Ok 'Режим питания: «Максимальная производительность».' }

    # Внутри активной схемы (на сети): процессор 100%, без парковки, PCIe без энергосбережения
    $settings = @(
        @('SUB_PROCESSOR', 'PROCTHROTTLEMIN', 100),
        @('SUB_PROCESSOR', 'PROCTHROTTLEMAX', 100),
        @('SUB_PROCESSOR', 'PERFBOOSTMODE', 2),                # агрессивный турбобуст
        @('SUB_PROCESSOR', 'CPMINCORES', 100),                 # не парковать ядра
        @('SUB_PCIEXPRESS', 'ASPM', 0),
        @('SUB_USB', '48e6b7a6-50f5-4782-a5d4-53bb8f07e226', 0) # USB selective suspend (мышь/геймпад)
    )
    if ($target) {   # меняем только собственную схему PC-Boost, системные схемы не трогаем
        foreach ($s in $settings) { powercfg /setacvalueindex $target $s[0] $s[1] $s[2] 2>&1 | Out-Null }
        powercfg /setactive $target 2>&1 | Out-Null
        Ok 'Процессор на сети: 100% мин/макс, агрессивный Turbo Boost, без парковки ядер.'
    }
    Save-Store
}

# ================================================================ WINDOWS / ИГРОВЫЕ ТВИКИ
function Optimize-Gaming {
    Title 'Игровые настройки Windows'

    # Игровой режим
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1 | Out-Null
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AllowAutoGameMode' 1 | Out-Null
    Ok 'Игровой режим Windows включён.'

    # Фоновая запись Xbox Game Bar (съедает GPU)
    Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0 | Out-Null
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0 | Out-Null
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0 | Out-Null
    Ok 'Фоновая запись игр (Game DVR) отключена.'

    # Аппаратное планирование GPU
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2 | Out-Null
    Ok 'Аппаратное ускорение планирования GPU включено (после перезагрузки).'

    # Оптимизации для оконных игр (borderless работает как полноэкранный)
    Set-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings' 'SwapEffectUpgradeEnable=1;' 'String' | Out-Null
    Ok 'Оптимизация оконных игр включена.'

    # Планировщик мультимедиа: приоритет игр
    $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    Set-Reg $mm 'SystemResponsiveness' 10 | Out-Null
    Set-Reg "$mm\Tasks\Games" 'GPU Priority' 8 | Out-Null
    Set-Reg "$mm\Tasks\Games" 'Priority' 6 | Out-Null
    Set-Reg "$mm\Tasks\Games" 'Scheduling Category' 'High' 'String' | Out-Null
    Set-Reg "$mm\Tasks\Games" 'SFIO Priority' 'High' 'String' | Out-Null
    Ok 'Приоритет игр в планировщике мультимедиа повышен.'

    # Высокий приоритет процесса GTA (работает при каждом запуске игры)
    foreach ($e in $GameExes) {
        Set-Reg "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$e\PerfOptions" 'CpuPriorityClass' 3 | Out-Null
    }
    Ok 'GTA V будет автоматически запускаться с высоким приоритетом CPU.'

    # Предпочтение GPU «высокая производительность» для найденных exe
    foreach ($f in $script:GtaFolders) {
        foreach ($e in $GameExes) {
            $p = Join-Path $f $e
            if (Test-Path -LiteralPath $p) { Set-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $p 'GpuPreference=2;' 'String' | Out-Null }
        }
    }

    # Фоновые приложения
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1 | Out-Null
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BackgroundAppGlobalToggle' 0 | Out-Null
    Ok 'Фоновая работа приложений из Microsoft Store отключена.'

    # Визуальные эффекты: «наилучшее быстродействие», но со сглаживанием шрифтов
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 3 | Out-Null
    Set-Reg 'HKCU:\Control Panel\Desktop' 'UserPreferencesMask' ([byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00)) 'Binary' | Out-Null
    Set-Reg 'HKCU:\Control Panel\Desktop' 'FontSmoothing' '2' 'String' | Out-Null
    Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String' | Out-Null
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0 | Out-Null
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0 | Out-Null
    Ok 'Анимации и прозрачность отключены (меньше нагрузки на встроенную графику).'

    # Отключаем ускорение мыши (точнее прицеливание)
    Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' 'String' | Out-Null
    Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' 'String' | Out-Null
    Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' 'String' | Out-Null
    Ok 'Ускорение мыши отключено.'

    # Доставка обновлений (P2P раздача обновлений другим ПК) — выключить
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0 | Out-Null
    Ok 'Раздача обновлений Windows другим компьютерам отключена.'

    Save-Store
}

# ================================================================ ОЧИСТКА
function Clear-Junk {
    Title 'Очистка временных файлов'
    $before = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace
    foreach ($p in @($env:TEMP, "$env:SystemRoot\Temp")) {
        Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }
    try { Clear-RecycleBin -Force -ErrorAction SilentlyContinue } catch {}
    $after = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace
    Ok ("Освобождено: {0:N0} МБ (кэш шейдеров НЕ трогаем — иначе игра будет фризить)." -f [math]::Max(0, ($after - $before) / 1MB))
}

# ================================================================ ДРАЙВЕР
function Update-Driver {
    Title 'Драйвер видеокарты Intel'
    if (-not $script:DriverProblem) { Ok 'Драйвер графики в порядке.'; return }
    if (-not (Ask 'Установить Intel Driver & Support Assistant (официальная утилита Intel для обновления драйверов)?' $true)) { return }
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        winget install --id Intel.IntelDriverAndSupportAssistant -e --accept-package-agreements --accept-source-agreements
        Ok 'Утилита Intel установлена. Сейчас откроется её страница — нажмите «Загрузить все» и установите драйвер графики.'
    } else {
        Warn 'winget не найден — открываю сайт Intel, скачайте помощник вручную.'
    }
    Start-Process 'https://www.intel.com/content/www/us/en/support/intel-driver-support-assistant.html'
}

# ================================================================ DEFENDER
function Add-DefenderExclusion {
    if (-not $script:GtaFolders.Count) { return }
    Title 'Исключение GTA V из проверки антивирусом'
    Info 'Defender сканирует огромные архивы игры при подгрузке — это даёт фризы. Исключение снимает только проверку папки игры.'
    if (-not (Ask 'Добавить папку GTA V в исключения Защитника Windows?' $true)) { return }
    $added = @()
    if ($script:Store.Misc.Contains('DefenderExclusions')) { $added = @($script:Store.Misc['DefenderExclusions']) }
    foreach ($f in $script:GtaFolders) {
        try {
            Add-MpPreference -ExclusionPath $f -ErrorAction Stop
            if ($added -notcontains $f) { $added += $f }
            Ok "Исключено: $f"
        } catch { Warn "Не удалось: $($_.Exception.Message)" }
    }
    $script:Store.Misc['DefenderExclusions'] = $added
    Save-Store
}

# ================================================================ HVCI
function Disable-Hvci {
    Title 'Целостность памяти (HVCI) — опционально'
    Info 'Отключение «Целостности памяти» даёт около +5-10% FPS, но немного снижает защиту от вредоносных драйверов.'
    Info 'Microsoft сама рекомендует геймерам этот вариант. Включить обратно можно пунктом «Откатить всё».'
    if (-not (Ask 'Отключить целостность памяти?' $false)) { Info 'Оставлено как есть.'; return }
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled' 0 | Out-Null
    Save-Store
    Ok 'Целостность памяти будет отключена после перезагрузки.'
}

# ================================================================ НАСТРОЙКИ GTA V
function Optimize-GtaSettings {
    param([int]$W = 0, [int]$H = 0, [int]$Windowed = 0)
    Title 'Графика GTA V: оптимальный профиль для встроенной графики Intel'
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $base = Join-Path $docs 'Rockstar Games'
    $files = @(Get-ChildItem -LiteralPath $base -Recurse -Filter 'settings.xml' -ErrorAction SilentlyContinue |
               Where-Object { $_.DirectoryName -match 'GTA' })
    if (-not $files.Count) {
        Warn "Файл настроек GTA V не найден в $base."
        Info 'Запустите игру один раз (до главного меню), выйдите и запустите PC-Boost ещё раз.'
        return
    }
    if (Get-Process -Name 'GTA5', 'GTA5_Enhanced' -ErrorAction SilentlyContinue) { Warn 'Закройте GTA V перед изменением настроек!'; return }

    if ($W -gt 0) { $w = $W; $h = $H } else {
        Write-Host ''
        Write-Host '  Выберите разрешение игры (точнее подберёт пункт «Автоподбор по бенчмарку»):' -ForegroundColor White
        Write-Host '   1) 1280x720  — максимум FPS (рекомендуется для этого ноутбука)'
        Write-Host '   2) 1600x900  — компромисс'
        Write-Host '   3) 1920x1080 — родное, но FPS будет ниже'
        $r = Read-Host '  Ваш выбор [1]'
        switch ($r) { '2' { $w = 1600; $h = 900 } '3' { $w = 1920; $h = 1080 } default { $w = 1280; $h = 720 } }
    }

    # Ключ => значение. Меняем ТОЛЬКО те ключи, которые уже есть в файле — структура файла не ломается.
    $vals = [ordered]@{
        'Tessellation' = '0'; 'LodScale' = '0.000000'; 'PedLodBias' = '0.000000'; 'VehicleLodBias' = '0.000000'
        'ShadowQuality' = '1'; 'ReflectionQuality' = '0'; 'ReflectionMSAA' = '0'; 'SSAO' = '0'
        'AnisotropicFiltering' = '0'; 'MSAA' = '0'; 'MSAAFragments' = '0'; 'MSAAQuality' = '0'
        'TextureQuality' = '0'; 'ParticleQuality' = '0'; 'WaterQuality' = '0'; 'GrassQuality' = '0'; 'ShaderQuality' = '0'
        'Shadow_SoftShadows' = '0'; 'UltraShadows_Enabled' = 'false'; 'Shadow_ParticleShadows' = 'false'
        'Shadow_LongShadows' = 'false'; 'Shadow_Distance' = '1.000000'; 'Shadow_DisableScreenSizeCheck' = 'false'
        'Reflection_MipBlur' = 'false'; 'FXAA_Enabled' = 'true'; 'TXAA_Enabled' = 'false'
        'Lighting_FogVolumes' = 'false'; 'Shader_SSA' = 'false'; 'PostFX' = '0'; 'DoF' = 'false'
        'HdStreamingInFlight' = 'false'; 'MaxLodScale' = '0.000000'; 'MotionBlurStrength' = '0.000000'
        'CityDensity' = '0.000000'; 'PedVarietyMultiplier' = '0.000000'; 'VehicleVarietyMultiplier' = '0.000000'
        'ScreenWidth' = "$w"; 'ScreenHeight' = "$h"; 'VSync' = '0'; 'Windowed' = "$Windowed"; 'PauseOnFocusLoss' = '1'
    }
    $patched = @()
    if ($script:Store.Misc.Contains('GtaSettingsBackups')) { $patched = @($script:Store.Misc['GtaSettingsBackups']) }
    foreach ($f in $files) {
        $bak = "$($f.FullName).pcboost-backup"
        if (-not (Test-Path -LiteralPath $bak)) {
            Copy-Item -LiteralPath $f.FullName -Destination $bak -Force
            $patched += [ordered]@{ File = $f.FullName; Backup = $bak }
        }
        $xml = [IO.File]::ReadAllText($f.FullName)
        $n = 0
        foreach ($k in $vals.Keys) {
            $rx = "(<$k\s+value="")[^""]*("")"
            if ($xml -match $rx) { $xml = [regex]::Replace($xml, $rx, ('${1}' + $vals[$k] + '${2}')); $n++ }
        }
        [IO.File]::WriteAllText($f.FullName, $xml, (New-Object Text.UTF8Encoding($false)))
        Ok "$($f.FullName): изменено параметров — $n (оригинал: settings.xml.pcboost-backup)"
    }
    $script:Store.Misc['GtaSettingsBackups'] = $patched
    Save-Store
    if (-not $W) { Info 'В игре проверьте: Настройки > Графика — «Масштабирование кадра» = Выкл (1/1).' }
}

# ================================================================ ПЕРЕД ИГРОЙ
function Start-GameSession {
    Title 'Подготовка к игре'
    Add-Type -AssemblyName System.Windows.Forms
    if ([System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -ne 'Online') {
        Bad 'Подключите зарядку! От батареи графика работает на пониженных частотах.'
    } else { Ok 'Зарядка подключена.' }
    powercfg /overlaysetactive ded574b5-45a0-4f42-8737-46345c09c238 2>&1 | Out-Null

    $names = 'msedge', 'chrome', 'firefox', 'opera', 'browser', 'yandex', 'OneDrive', 'Teams', 'ms-teams', 'Spotify', 'Skype',
             'Telegram', 'WhatsApp', 'Viber', 'qbittorrent', 'uTorrent', 'AnyDesk', 'MicrosoftEdgeUpdate', 'Widgets', 'PhoneExperienceHost'
    $procs = @(Get-Process -Name $names -ErrorAction SilentlyContinue)
    if ($procs.Count) {
        $grouped = $procs | Group-Object ProcessName | ForEach-Object {
            [pscustomobject]@{ Name = $_.Name; MB = [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB) }
        } | Sort-Object MB -Descending
        foreach ($g in $grouped) { Info ("{0,-22} {1,6} МБ" -f $g.Name, $g.MB) }
        if (Ask 'Закрыть эти программы на время игры (несохранённые данные в них будут потеряны)?' $true) {
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
            Ok 'Закрыто. Память и процессор свободны для игры.'
        }
    } else { Ok 'Лишних фоновых программ не найдено.' }
    if ($script:Store.Misc.Contains('Smooth60')) {
        $rt = Join-Path ${env:ProgramFiles(x86)} 'RivaTuner Statistics Server\RTSS.exe'
        if ((Test-Path -LiteralPath $rt) -and -not (Get-Process -Name 'RTSS' -ErrorAction SilentlyContinue)) { Start-Process -FilePath $rt }
        if (Get-Process -Name 'RTSS' -ErrorAction SilentlyContinue) { Ok 'RTSS запущен (ограничение FPS для GTA V).' }
        if ((Test-LosslessScaling) -and -not (Get-Process -Name 'LosslessScaling' -ErrorAction SilentlyContinue)) {
            Start-Process 'steam://rungameid/993090'; Ok 'Запускаю Lossless Scaling. В игре нажмите Ctrl+Alt+S.'
        }
    }
    Info 'Не забудьте: Fn+F (или MyASUS > Режим вентилятора) — режим «Производительность».'
}

# ================================================================ ОТКАТ
function Restore-All {
    Title 'Откат всех изменений PC-Boost'
    if (-not (Test-Path $BackupFile)) { Warn 'Бэкап не найден — PC-Boost ещё ничего не менял.'; return }
    if (-not (Ask 'Вернуть все настройки как были до PC-Boost?' $true)) { return }

    foreach ($id in @($script:Store.Registry.Keys)) {
        $e = $script:Store.Registry[$id]
        try {
            if (-not $e.Exists) {
                Remove-ItemProperty -LiteralPath $e.Path -Name $e.Name -Force -ErrorAction SilentlyContinue
            } else {
                $v = $e.Value
                $t = switch ($e.Kind) { 'DWord' { 'DWord' } 'QWord' { 'QWord' } 'Binary' { 'Binary' } 'ExpandString' { 'ExpandString' } 'MultiString' { 'MultiString' } default { 'String' } }
                if ($t -eq 'Binary') { $v = [byte[]]@($v | ForEach-Object { [byte]$_ }) }
                if ($t -eq 'MultiString') { $v = [string[]]@($v) }
                New-ItemProperty -LiteralPath $e.Path -Name $e.Name -Value $v -PropertyType $t -Force | Out-Null
            }
        } catch { Warn "Не удалось вернуть $id : $($_.Exception.Message)" }
    }
    Ok 'Реестр восстановлен.'

    $m = $script:Store.Misc
    if ($m.Contains('OrigPowerScheme') -and $m['OrigPowerScheme']) { powercfg /setactive $m['OrigPowerScheme'] 2>&1 | Out-Null }
    if ($m.Contains('CreatedPowerScheme')) { powercfg /delete $m['CreatedPowerScheme'] 2>&1 | Out-Null }
    powercfg /overlaysetactive 00000000-0000-0000-0000-000000000000 2>&1 | Out-Null
    Ok 'Схема электропитания восстановлена.'

    if ($m.Contains('DefenderExclusions')) {
        foreach ($f in @($m['DefenderExclusions'])) { try { Remove-MpPreference -ExclusionPath $f -ErrorAction Stop } catch {} }
        Ok 'Исключения антивируса удалены.'
    }
    if ($m.Contains('GtaSettingsBackups')) {
        foreach ($b in @($m['GtaSettingsBackups'])) {
            if (Test-Path -LiteralPath $b.Backup) { Move-Item -LiteralPath $b.Backup -Destination $b.File -Force; Ok "Настройки GTA восстановлены: $($b.File)" }
        }
    }
    if ($m.Contains('CommandlineFiles')) {
        foreach ($c in @($m['CommandlineFiles'])) {
            if ($c.Backup -and (Test-Path -LiteralPath $c.Backup)) { Move-Item -LiteralPath $c.Backup -Destination $c.File -Force }
            elseif (Test-Path -LiteralPath $c.File) { Remove-Item -LiteralPath $c.File -Force }
        }
        Ok 'commandline.txt GTA V восстановлен.'
    }
    if ($m.Contains('RtssProfile') -and (Test-Path -LiteralPath $m['RtssProfile'])) { Remove-Item -LiteralPath $m['RtssProfile'] -Force; Ok 'Профиль RTSS для GTA V удалён.' }
    $svcs = ConvertTo-Dict $m['Services']
    foreach ($n in @($svcs.Keys)) {
        try { Set-Service -Name $n -StartupType $svcs[$n] -ErrorAction Stop; if ($svcs[$n] -ne 'Disabled') { Start-Service -Name $n -ErrorAction SilentlyContinue } } catch {}
    }
    if ($svcs.Count) { Ok 'Службы восстановлены.' }
    Move-Item $BackupFile (Join-Path $DataDir ('backup-restored-{0:yyyyMMdd-HHmmss}.json' -f (Get-Date))) -Force
    $script:Store = Load-Store
    Ok 'Готово. Перезагрузите компьютер.'
}

# ================================================================ ФОНОВАЯ НАГРУЗКА (по мотивам ChrisTitusTech/winutil)
function ConvertTo-Dict($o) {
    if ($o -is [System.Collections.IDictionary]) { return $o }
    $d = [ordered]@{}
    if ($o) { foreach ($p in $o.PSObject.Properties) { $d[$p.Name] = $p.Value } }
    return $d
}

function Set-Svc([string]$Name, [string]$StartType) {
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) { return }
    $saved = ConvertTo-Dict $script:Store.Misc['Services']
    if (-not $saved.Contains($Name)) { $saved[$Name] = $svc.StartType.ToString() }
    $script:Store.Misc['Services'] = $saved
    try {
        Set-Service -Name $Name -StartupType $StartType -ErrorAction Stop
        if ($StartType -eq 'Disabled') { Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue }
    } catch { Warn "Служба $Name : $($_.Exception.Message)" }
}

function Optimize-Background {
    Title 'Фоновая нагрузка Windows'
    # Телеметрия: служба DiagTrack периодически грузит CPU и диск
    $null = Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
    $null = Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
    $null = Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
    Set-Svc 'DiagTrack' 'Disabled'
    Set-Svc 'dmwappushservice' 'Disabled'
    Ok 'Телеметрия и служба DiagTrack отключены.'

    # Журнал действий, автоустановка «рекомендованных» приложений, подсказки
    $null = Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'PublishUserActivities' 0
    $null = Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'UploadUserActivities' 0
    $null = Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    foreach ($n in 'SilentInstalledAppsEnabled', 'SystemPaneSuggestionsEnabled', 'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled') {
        $null = Set-Reg $cdm $n 0
    }
    Ok 'Журнал действий и автоустановка рекламных приложений отключены.'

    # Виджеты и Copilot висят в памяти постоянно
    $null = Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
    $null = Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
    Ok 'Виджеты и Copilot отключены.'

    # Edge не сидит в фоне после закрытия
    $null = Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0
    $null = Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0
    Ok 'Edge больше не работает в фоне (в Edge может появиться надпись «управляется организацией» — это нормально).'
    Save-Store
}

# ================================================================ GTA V LEGACY: commandline.txt
function Get-GtaGameDir {
    $dirs = @(Find-GtaFolders | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'GTA5.exe') })
    if ($dirs.Count -ge 1) { Ok "GTA V Legacy: $($dirs[0])"; return $dirs[0] }
    Warn 'Папка GTA V (Legacy) не найдена автоматически.'
    $p = Read-Host '  Вставьте путь к папке, где лежит GTA5.exe (например D:\Games\Grand Theft Auto V)'
    if ($p) { $p = $p.Trim().Trim('"') }
    if ($p -and (Test-Path -LiteralPath (Join-Path $p 'GTA5.exe'))) { return $p }
    Bad 'В этой папке нет GTA5.exe.'
    return $null
}

function Get-GtaArgs([int]$W, [int]$H, [string]$Display = 'fullscreen') {
    # Официальные параметры запуска GTA V (commandline.txt в папке игры). Они применяются при каждом запуске
    # и не дают игре «сбросить» разрешение. Это штатная функция игры, бана за неё нет.
    return @('-DX11', "-$Display", "-width $W", "-height $H", '-noInGameDOF', '-ignoreDifferentVideoCard')
}

function Write-GtaCommandline([string]$Dir, [string[]]$Lines) {
    $file = Join-Path $Dir 'commandline.txt'
    $list = @()
    if ($script:Store.Misc.Contains('CommandlineFiles')) { $list = @($script:Store.Misc['CommandlineFiles']) }
    if (-not ($list | Where-Object { $_.File -eq $file })) {
        $bak = $null
        if (Test-Path -LiteralPath $file) { $bak = "$file.pcboost-backup"; Copy-Item -LiteralPath $file -Destination $bak -Force }
        $list += [ordered]@{ File = $file; Backup = $bak }
        $script:Store.Misc['CommandlineFiles'] = $list
        Save-Store
    }
    [IO.File]::WriteAllLines($file, $Lines, (New-Object Text.ASCIIEncoding))
}

# ================================================================ АВТОПОДБОР ПО БЕНЧМАРКУ
function Start-Gta([string]$Dir) {
    if ($Dir -match 'steamapps') { Start-Process 'steam://rungameid/271590'; return $true }
    if ($Dir -notmatch 'Epic' -and (Test-Path -LiteralPath (Join-Path $Dir 'PlayGTAV.exe'))) {
        Start-Process -FilePath (Join-Path $Dir 'PlayGTAV.exe') -WorkingDirectory $Dir; return $true
    }
    Warn 'Запустите GTA V вручную (через Epic Games / Rockstar Launcher) — тест начнётся сам.'
    return $false
}

function Read-BenchResult([string]$File) {
    $lines = @(Get-Content -LiteralPath $File)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $idx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match 'Frames Per Second') { $idx = $i; break } }
    if ($idx -lt 0) { return $null }
    $passes = @()
    for ($i = $idx + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*Pass\s+(\d+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)') {
            $passes += [pscustomobject]@{
                Pass = [int]$Matches[1]
                Min  = [double]::Parse($Matches[2], $inv)
                Max  = [double]::Parse($Matches[3], $inv)
                Avg  = [double]::Parse($Matches[4], $inv)
            }
        } elseif ($passes.Count) { break }
    }
    if (-not $passes.Count) { return $null }
    return [pscustomobject]@{
        Avg      = ($passes | Measure-Object Avg -Average).Average
        WorstAvg = ($passes | Measure-Object Avg -Minimum).Minimum
        Passes   = $passes
    }
}

function Invoke-GtaBenchmark([string]$Dir, [int]$W, [int]$H) {
    $rdir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Rockstar Games'
    Get-Process -Name 'GTA5', 'PlayGTAV' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Optimize-GtaSettings -W $W -H $H -Windowed 0 | Out-Null
    Write-GtaCommandline $Dir (@(Get-GtaArgs $W $H 'fullscreen') + @('-benchmark', '-benchmarkIterations 1'))
    $start = Get-Date
    Write-Host ''
    Info ("Тест {0}x{1}: игра запустится и сама прогонит встроенный бенчмарк (~5 мин). Ничего не нажимайте. Esc в этом окне — прервать." -f $W, $H)
    $null = Start-Gta $Dir
    $deadline = $start.AddMinutes(25)
    $file = $null
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        $file = Get-ChildItem -LiteralPath $rdir -Recurse -Filter '*.txt' -ErrorAction SilentlyContinue |
                Where-Object { $_.DirectoryName -match 'Benchmark' -and $_.LastWriteTime -gt $start } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($file) { Start-Sleep -Seconds 5; break }
        try { if ([Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'Escape') { Warn 'Тест прерван.'; break } } catch {}
    }
    # ждём, пока игра закроется сама, иначе закрываем
    for ($i = 0; $i -lt 24 -and (Get-Process -Name 'GTA5' -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Seconds 5 }
    Get-Process -Name 'GTA5' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 5
    if (-not $file) { return $null }
    Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $DataDir ("bench-{0}x{1}-{2:yyyyMMdd-HHmmss}.txt" -f $W, $H, (Get-Date))) -Force
    return Read-BenchResult $file.FullName
}

function Get-RefreshRate {
    $hz = (Get-CimInstance Win32_VideoController | Measure-Object CurrentRefreshRate -Maximum).Maximum
    if (-not $hz -or $hz -lt 30) { $hz = 60 }
    return [int]$hz
}

function Invoke-AutoTune {
    Title 'Автоподбор GTA V Legacy по реальному бенчмарку на ЭТОМ ноутбуке'
    Info 'Скрипт сам запускает встроенный тест GTA V при разных разрешениях, измеряет FPS'
    Info 'и оставляет самое высокое разрешение, на котором КАЖДАЯ сцена теста держит 58+ FPS.'
    Info 'Займёт 5-15 минут. Подключите зарядку, включите Fn+F «Производительность», закройте браузер.'
    Add-Type -AssemblyName System.Windows.Forms
    if ([System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -ne 'Online') {
        Bad 'Ноутбук работает от батареи — результаты будут занижены. Подключите зарядку.'
    }
    if (-not (Ask 'Начать тест?' $true)) { return }
    $dir = Get-GtaGameDir
    if (-not $dir) { return }

    $ladder  = @(@(1280, 720), @(1600, 900), @(1920, 1080))
    $results = @()
    $best    = $null
    try {
        foreach ($r in $ladder) {
            $res = Invoke-GtaBenchmark $dir $r[0] $r[1]
            if (-not $res) { Warn 'Результат теста не получен (игра не запустилась или тест прерван).'; break }
            $row = [pscustomobject]@{ W = $r[0]; H = $r[1]; Avg = [math]::Round($res.Avg, 1); Worst = [math]::Round($res.WorstAvg, 1) }
            $results += $row
            $msg = "{0}x{1}: средний {2} FPS, самая тяжёлая сцена {3} FPS" -f $row.W, $row.H, $row.Avg, $row.Worst
            if ($row.Worst -ge 58) { Ok $msg; $best = $row } else { Warn $msg; break }
        }
    } finally {
        # Всегда убираем флаги бенчмарка из commandline.txt
        $fw = 1280; $fh = 720
        if ($best) { $fw = $best.W; $fh = $best.H }
        Write-GtaCommandline $dir (Get-GtaArgs $fw $fh 'fullscreen')
        Optimize-GtaSettings -W $fw -H $fh -Windowed 0 | Out-Null
    }
    if ($results.Count) {
        $results | Export-Csv -Path (Join-Path $DataDir 'benchmark-results.csv') -NoTypeInformation -Encoding UTF8
        $script:Store.Misc['LastBenchmark'] = $results
        Save-Store
    }

    Title 'Результат'
    if ($best) {
        Ok ("Стабильные 60 FPS без хитростей: {0}x{1}, полноэкранный режим. Уже записано в игру." -f $best.W, $best.H)
        return
    }
    if (-not $results.Count) { return }
    $r720 = $results[0]
    Warn ("Даже в 1280x720 самая тяжёлая сцена даёт {0} FPS — честных стабильных 60 это железо в GTA V не выдаёт." -f $r720.Worst)
    if ($r720.Worst -ge 33) {
        Ok 'Запаса хватает на режим «Плавные 60»: игра держит ровные 30, генерация кадров удваивает до 60 на экране.'
        if (Ask 'Настроить режим «Плавные 60» сейчас?' $true) { Enable-Smooth60 }
    } else {
        Bad 'Даже ровные 30 FPS не держатся. Почти наверняка мешает одно из:'
        Info ' - не установлен/старый драйвер Intel (пункт «Диагностика»);'
        Info ' - память работает в одноканальном режиме (1 модуль);'
        Info ' - ноутбук от батареи или в тихом режиме вентилятора (Fn+F).'
        Info 'Исправьте это и запустите автоподбор ещё раз.'
    }
}

# ================================================================ РЕЖИМ «ПЛАВНЫЕ 60»
function Set-RtssLimit([int]$Cap) {
    $dir = Join-Path ${env:ProgramFiles(x86)} 'RivaTuner Statistics Server'
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'RTSS.exe'))) {
        Info 'Устанавливаю RivaTuner Statistics Server (бесплатный ограничитель кадров с идеально ровным темпом)...'
        if (Get-Command winget -ErrorAction SilentlyContinue) {
            winget install --id Guru3D.RTSS -e --accept-package-agreements --accept-source-agreements | Out-Host
        }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'RTSS.exe'))) {
        Warn 'RTSS установить автоматически не вышло. Скачайте с https://www.guru3d.com/download/rtss-rivatuner-statistics-server-download/'
        Warn "и запустите этот пункт ещё раз. Или ограничьте FPS до $Cap вручную в Intel Graphics Software."
        return $false
    }
    $global = Join-Path $dir 'Profiles\Global'
    $prof   = Join-Path $dir 'Profiles\GTA5.exe.cfg'
    if (-not (Test-Path -LiteralPath $global)) {
        Start-Process -FilePath (Join-Path $dir 'RTSS.exe'); Start-Sleep -Seconds 5   # RTSS создаёт профили при первом запуске
    }
    if (Test-Path -LiteralPath $global) {
        $txt = Get-Content -LiteralPath $global -Raw
        if ($txt -match '(?m)^Limit=') { $txt = $txt -replace '(?m)^Limit=.*$', "Limit=$Cap" }
        else { $txt = $txt -replace '(?m)^\[Framerate\]\s*$', "[Framerate]`r`nLimit=$Cap" }
        Set-Content -LiteralPath $prof -Value $txt -Encoding ASCII
    } else {
        Set-Content -LiteralPath $prof -Value "[Framerate]`r`nLimit=$Cap" -Encoding ASCII
    }
    $script:Store.Misc['RtssProfile'] = $prof
    Save-Store
    # перезапуск RTSS, чтобы он подхватил новый профиль (автозапуск делает GAME-READY.bat)
    Get-Process -Name 'RTSS' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
    Start-Process -FilePath (Join-Path $dir 'RTSS.exe')
    Ok "RTSS: GTA V ограничена ровно $Cap FPS (без рывков и скачков кадров)."
    return $true
}

function Test-LosslessScaling {
    $steam = $null
    try { $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction Stop).SteamPath } catch {}
    if (-not $steam) { return $false }
    $libs = @($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) { foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace '\\\\', '\') } }
    foreach ($l in $libs) { if (Test-Path -LiteralPath (Join-Path $l 'steamapps\appmanifest_993090.acf')) { return $true } }
    return $false
}

function Enable-Smooth60 {
    Title 'Режим «Плавные 60»: ровные 30 кадров игры + генерация кадров x2'
    Info 'Как это работает: игра рендерит стабильные 30 FPS (на это у видеоядра хватает сил с запасом),'
    Info 'а Lossless Scaling вставляет между ними сгенерированные кадры — на экране ровные 60 FPS.'
    Info 'Задержка ввода чуть выше, чем у «настоящих» 60, но для сюжетки и свободной езды это незаметно.'
    $dir = Get-GtaGameDir
    if (-not $dir) { return }
    $hz   = Get-RefreshRate
    $mult = if ($hz -ge 90) { 3 } else { 2 }
    $cap  = [int][math]::Floor($hz / $mult)
    Info "Частота экрана: $hz Гц  =>  игра $cap FPS x$mult = $($cap * $mult) FPS на экране."

    # Lossless Scaling работает только с оконным режимом: игра в окне 1280x720, LS растягивает на весь экран.
    Write-GtaCommandline $dir (Get-GtaArgs 1280 720 'windowed')
    Optimize-GtaSettings -W 1280 -H 720 -Windowed 1 | Out-Null
    Ok 'GTA V: оконный режим 1280x720 (Lossless Scaling растянет на весь экран).'
    $null = Set-RtssLimit $cap
    $script:Store.Misc['Smooth60'] = $true
    Save-Store

    if (Test-LosslessScaling) { Ok 'Lossless Scaling найден.' }
    else {
        Warn 'Lossless Scaling не установлен. Это платная программа в Steam (~300 руб./7$), бесплатной замены такого же качества для Intel нет.'
        if (Ask 'Открыть страницу Lossless Scaling в Steam?' $true) { Start-Process 'steam://store/993090' }
    }
    Write-Host @"

  Настройки Lossless Scaling (один раз):
    Scaling mode ........ Auto, Aspect ratio
    Scaling type ........ LS1  (или AMD FSR, если LS1 тяжёлый)
    Frame generation .... LSFG 3   Mode: Fixed   Multiplier: $mult
    Flow scale .......... 50%   (снижает нагрузку на видеоядро)
    Sync mode ........... Off (allow tearing) — минимальная задержка
    Capture API ......... WGC

  Как играть:
    1) Запустите GAME-READY.bat (он же запустит RTSS и Lossless Scaling).
    2) Запустите GTA V, дождитесь загрузки.
    3) Нажмите Ctrl+Alt+S — игра развернётся на весь экран с 60 FPS.
"@ -ForegroundColor White
}

# ================================================================ ИТОГ
function Show-Manual {
    Title 'Что ещё важно (даёт больше FPS, чем любые твики)'
    Write-Host @'
  1. Играйте ТОЛЬКО с подключённой зарядкой.
  2. Fn+F (или MyASUS > Настройки устройства > Режим вентилятора) > «Производительность».
  3. Пункт меню «Автоподбор по бенчмарку» сам найдёт лучшее разрешение для 60 FPS.
     Если честных 60 нет — пункт «Плавные 60» (ровные 30 + генерация кадров x2).
  4. В игре: Настройки > Графика > «Масштабирование кадра» = Выкл (1/1),
     Расширенная графика — всё выключено.
  5. Если диагностика показала «модулей: 1» — вторая планка DDR5 (двухканал)
     даёт +20-40% FPS. Это самый сильный апгрейд для встроенной графики.
'@ -ForegroundColor White
}

function Invoke-Full {
    Show-Diagnostics
    if (-not (Ask 'Начать оптимизацию?' $true)) { return }
    New-RestorePointSafe
    Optimize-Power
    Optimize-Gaming
    Optimize-Background
    Clear-Junk
    Add-DefenderExclusion
    Optimize-GtaSettings
    Disable-Hvci
    Update-Driver
    Show-Manual
    Title 'Готово!'
    Ok "Лог: $LogFile"
    Ok "Бэкап для отката: $BackupFile"
    Info 'ПОСЛЕ ПЕРЕЗАГРУЗКИ запустите START.bat > 2) Автоподбор по бенчмарку.'
    if (Ask 'Перезагрузить компьютер сейчас (нужно для части настроек)?' $true) { Restart-Computer -Force }
}

# ================================================================ МЕНЮ
if ($Mode -eq 'game') { Start-GameSession; Read-Host '  Нажмите Enter, чтобы закрыть'; exit }

while ($true) {
    Clear-Host
    Write-Host ''
    Write-Host '   ██████╗  ██████╗    ██████╗  ██████╗  ██████╗ ███████╗████████╗' -ForegroundColor Cyan
    Write-Host '   ██╔══██╗██╔════╝    ██╔══██╗██╔═══██╗██╔═══██╗██╔════╝╚══██╔══╝' -ForegroundColor Cyan
    Write-Host '   ██████╔╝██║         ██████╔╝██║   ██║██║   ██║███████╗   ██║   ' -ForegroundColor Cyan
    Write-Host '   ██╔═══╝ ██║         ██╔══██╗██║   ██║██║   ██║╚════██║   ██║   ' -ForegroundColor Cyan
    Write-Host '   ██║     ╚██████╗    ██████╔╝╚██████╔╝╚██████╔╝███████║   ██║   ' -ForegroundColor Cyan
    Write-Host '   ╚═╝      ╚═════╝    ╚═════╝  ╚═════╝  ╚═════╝ ╚══════╝   ╚═╝   ' -ForegroundColor Cyan
    Write-Host '        ASUS Vivobook 15 X1504MA  •  Intel Core 5 315  •  GTA V Legacy' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '   1) Полная оптимизация Windows (сделать первым, потом перезагрузка)' -ForegroundColor White
    Write-Host '   2) Автоподбор GTA V по бенчмарку (ищет разрешение для 60 FPS)' -ForegroundColor White
    Write-Host '   3) Режим «Плавные 60» (ровные 30 + генерация кадров x2)' -ForegroundColor White
    Write-Host '   4) Подготовка к игре (закрыть фон, запустить RTSS/Lossless Scaling)' -ForegroundColor White
    Write-Host '   5) Диагностика' -ForegroundColor White
    Write-Host '   6) Только графика GTA V (ручной выбор разрешения)' -ForegroundColor White
    Write-Host '   7) Откатить всё' -ForegroundColor White
    Write-Host '   0) Выход' -ForegroundColor White
    Write-Host ''
    $choice = Read-Host '   Выберите пункт'
    if ($choice -notin @('0', '1', '2', '3', '4', '5', '6', '7')) { continue }
    switch ($choice) {
        '1' { Invoke-Full }
        '2' { Invoke-AutoTune }
        '3' { Enable-Smooth60 }
        '4' { Start-GameSession }
        '5' { Show-Diagnostics; Show-Manual }
        '6' { Optimize-GtaSettings }
        '7' { Restore-All }
        '0' { try { Stop-Transcript | Out-Null } catch {}; exit }
    }
    Write-Host ''
    Read-Host '  Нажмите Enter, чтобы вернуться в меню' | Out-Null
}

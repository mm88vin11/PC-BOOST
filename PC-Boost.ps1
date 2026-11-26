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

    Write-Host ''
    Write-Host '  Выберите разрешение игры:' -ForegroundColor White
    Write-Host '   1) 1280x720  — максимум FPS (рекомендуется для этого ноутбука)'
    Write-Host '   2) 1600x900  — компромисс'
    Write-Host '   3) 1920x1080 — родное, но FPS будет ниже'
    $r = Read-Host '  Ваш выбор [1]'
    switch ($r) { '2' { $w = 1600; $h = 900 } '3' { $w = 1920; $h = 1080 } default { $w = 1280; $h = 720 } }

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
        'ScreenWidth' = "$w"; 'ScreenHeight' = "$h"; 'VSync' = '0'; 'Windowed' = '0'; 'PauseOnFocusLoss' = '1'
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
    Info 'В игре проверьте: Настройки > Графика — разрешение и «Масштабирование кадра» = Выкл (1/1).'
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
    [GC]::Collect()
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
    Move-Item $BackupFile (Join-Path $DataDir ('backup-restored-{0:yyyyMMdd-HHmmss}.json' -f (Get-Date))) -Force
    $script:Store = Load-Store
    Ok 'Готово. Перезагрузите компьютер.'
}

# ================================================================ ИТОГ
function Show-Manual {
    Title 'Что сделать вручную (2 минуты, даёт больше всего FPS)'
    Write-Host @'
  1. Играйте ТОЛЬКО с подключённой зарядкой.
  2. Fn+F (или MyASUS > Настройки устройства > Режим вентилятора) > «Производительность».
  3. В GTA V: Настройки > Графика:
       - DirectX 11, разрешение 1280x720, Масштабирование кадра: Выкл
       - Плотность населения/разнообразие/дальность: минимум
       - Вертикальная синхронизация: Выкл
     Расширенная графика — всё выключено.
  4. Для стабильной картинки ограничьте FPS (Intel Graphics Software >
     Графика > Ограничитель кадров, например 40 или 45): ровные 40 ощущаются
     плавнее, чем скачущие 30-55.
  5. Хотите на экране 60+? Используйте генерацию кадров:
       - GTA V Enhanced: включите AMD FSR 3 + Frame Generation в настройках;
       - или программа Lossless Scaling (Steam) — режим LSFG x2,
         превращает стабильные 30-40 в 60-80 кадров на экране.
  6. Если в ноутбуке одна планка памяти — вторая планка DDR5 (двухканал)
     даёт +20-40% FPS. Это самый сильный апгрейд для встроенной графики.
'@ -ForegroundColor White
}

function Invoke-Full {
    Show-Diagnostics
    if (-not (Ask 'Начать оптимизацию?' $true)) { return }
    New-RestorePointSafe
    Optimize-Power
    Optimize-Gaming
    Clear-Junk
    Add-DefenderExclusion
    Optimize-GtaSettings
    Disable-Hvci
    Update-Driver
    Show-Manual
    Title 'Готово!'
    Ok "Лог: $LogFile"
    Ok "Бэкап для отката: $BackupFile"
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
    Write-Host '        ASUS Vivobook 15 X1504MA  •  Intel Core 5 315  •  GTA V' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '   1) Полная оптимизация (рекомендуется)' -ForegroundColor White
    Write-Host '   2) Подготовка к игре (закрыть фоновые программы)' -ForegroundColor White
    Write-Host '   3) Только диагностика' -ForegroundColor White
    Write-Host '   4) Только настройки графики GTA V' -ForegroundColor White
    Write-Host '   5) Откатить всё' -ForegroundColor White
    Write-Host '   0) Выход' -ForegroundColor White
    Write-Host ''
    $choice = Read-Host '   Выберите пункт'
    if ($choice -notin @('0', '1', '2', '3', '4', '5')) { continue }
    switch ($choice) {
        '1' { Invoke-Full }
        '2' { Start-GameSession }
        '3' { Show-Diagnostics; Show-Manual }
        '4' { Optimize-GtaSettings }
        '5' { Restore-All }
        '0' { try { Stop-Transcript | Out-Null } catch {}; exit }
    }
    Write-Host ''
    Read-Host '  Нажмите Enter, чтобы вернуться в меню' | Out-Null
}

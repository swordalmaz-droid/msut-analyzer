# Интерактивный анализатор параметров МСУ-Т (запуск из коробки на Windows)
# Запуск: двойной клик по run_analyzer.bat или:
#   powershell -ExecutionPolicy Bypass -File msut_analyzer\msut_analyzer.ps1 [-CsvPath файл.csv] [-NoMenu]
param(
    [string]$CsvPath = "",
    [switch]$NoMenu
)
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8

$inv = [System.Globalization.CultureInfo]::InvariantCulture
$defaultCsv = if ($CsvPath -and (Test-Path $CsvPath)) { (Resolve-Path $CsvPath).Path } else { Join-Path $PSScriptRoot "sample_msut_log.csv" }
$reportPath = Join-Path $PSScriptRoot "msut_report.txt"

$PRESETS = @{
    "1" = @{ Name = "Стандартный (учебный)";       SlipThresholdKmh = 2.5; ImbalancePct = 10.0; OilWarnC = 90.0; WaterWarnC = 92.0; TrendSteps = 3 }
    "2" = @{ Name = "Строгий (раннее предупрежд.)"; SlipThresholdKmh = 1.8; ImbalancePct = 7.0;  OilWarnC = 86.0; WaterWarnC = 88.0; TrendSteps = 2 }
    "3" = @{ Name = "Критический (только сильные)"; SlipThresholdKmh = 5.0; ImbalancePct = 15.0; OilWarnC = 93.0; WaterWarnC = 94.0; TrendSteps = 3 }
}

function Copy-Cfg($src) {
    return @{
        Name             = $src.Name
        SlipThresholdKmh = $src.SlipThresholdKmh
        ImbalancePct     = $src.ImbalancePct
        OilWarnC         = $src.OilWarnC
        WaterWarnC       = $src.WaterWarnC
        TrendSteps       = $src.TrendSteps
    }
}

function Parse-Num([string]$s, [double]$fallback) {
    if ([string]::IsNullOrWhiteSpace($s)) { return $fallback }
    $norm = $s.Trim().Replace(',', '.')
    $val = 0.0
    if ([double]::TryParse($norm, [System.Globalization.NumberStyles]::Float, $inv, [ref]$val)) {
        return $val
    }
    return $fallback
}

function Clear-ScreenSafe {
    if (-not $NoMenu -and -not [Console]::IsOutputRedirected) {
        try { Clear-Host } catch {}
    } else {
        Write-Host ""
        Write-Host "====================================================" -ForegroundColor DarkGray
    }
}

function Show-Header([string]$sourceName, [int]$rowCount) {
    Write-Host "====================================================" -ForegroundColor Cyan
    Write-Host "  Анализатор параметров МСУ-Т" -ForegroundColor White
    Write-Host "  Файл: $sourceName ($rowCount отсчётов)" -ForegroundColor Gray
    Write-Host "====================================================" -ForegroundColor Cyan
    Write-Host ""
}

function Load-LogRows([string]$path) {
    $raw = Import-Csv -Path $path -Delimiter ';'
    $list = New-Object 'System.Collections.Generic.List[object]'
    foreach ($r in $raw) {
        $list.Add([PSCustomObject]@{
            time_s          = [int](Parse-Num $r.time_s 0)
            speed_ref_kmh   = Parse-Num $r.speed_ref_kmh 0
            speed_axle1_kmh = Parse-Num $r.speed_axle1_kmh 0
            speed_axle2_kmh = Parse-Num $r.speed_axle2_kmh 0
            diesel_rpm      = Parse-Num $r.diesel_rpm 0
            gen_voltage_v   = Parse-Num $r.gen_voltage_v 0
            ted1_current_a  = Parse-Num $r.ted1_current_a 0
            ted2_current_a  = Parse-Num $r.ted2_current_a 0
            oil_temp_c      = Parse-Num $r.oil_temp_c 0
            water_temp_c    = Parse-Num $r.water_temp_c 0
        })
    }
    return ,$list
}

function Format-Window($events) {
    if ($events.Count -eq 0) { return "не зафиксировано" }
    $tStart = $events[0].Time
    $tEnd   = $events[$events.Count - 1].Time
    return "$tStart–$tEnd с ($($events.Count) отсч.)"
}

function Run-Analysis($rows, $cfg, [string]$sourceName) {
    $slipEvents = New-Object 'System.Collections.Generic.List[object]'
    $imbEvents  = New-Object 'System.Collections.Generic.List[object]'
    $heatEvents = New-Object 'System.Collections.Generic.List[object]'
    $oilTemps   = New-Object 'System.Collections.Generic.List[double]'

    foreach ($r in $rows) {
        $t = $r.time_s
        $oilTemps.Add($r.oil_temp_c)

        $d1 = [Math]::Abs($r.speed_axle1_kmh - $r.speed_ref_kmh)
        $d2 = [Math]::Abs($r.speed_axle2_kmh - $r.speed_ref_kmh)
        $dMax = [Math]::Max($d1, $d2)
        if ($dMax -ge $cfg.SlipThresholdKmh) {
            $axle = if ($d1 -ge $d2) { "Ось 1" } else { "Ось 2" }
            $slipEvents.Add([PSCustomObject]@{ Time = $t; Detail = "${axle}: +$([Math]::Round($dMax,1)) км/ч к эталону" })
        }

        $iAvg = ($r.ted1_current_a + $r.ted2_current_a) / 2.0
        if ($iAvg -gt 0) {
            $imbPct = ([Math]::Abs($r.ted1_current_a - $r.ted2_current_a) / $iAvg) * 100.0
            if ($imbPct -ge $cfg.ImbalancePct) {
                $imbEvents.Add([PSCustomObject]@{ Time = $t; Detail = "ТЭД1=$($r.ted1_current_a) А, ТЭД2=$($r.ted2_current_a) А (перекос $([Math]::Round($imbPct,1))%)" })
            }
        }

        $isRising = $false
        $n = $oilTemps.Count
        $ts = [int]$cfg.TrendSteps
        if ($ts -gt 0 -and $n -ge ($ts + 1)) {
            $isRising = $true
            for ($k = $n - $ts; $k -lt $n; $k++) {
                if ($oilTemps[$k] -le $oilTemps[$k - 1]) { $isRising = $false; break }
            }
        }
        if ($r.oil_temp_c -ge $cfg.OilWarnC -or $r.water_temp_c -ge $cfg.WaterWarnC) {
            $tag = if ($isRising) { "порог + рост" } else { "порог (без роста / снижение)" }
            $heatEvents.Add([PSCustomObject]@{ Time = $t; Detail = "Масло $($r.oil_temp_c) C, вода $($r.water_temp_c) C ($tag)" })
        }
    }

    $sb = New-Object System.Text.StringBuilder
    $null = $sb.AppendLine("Режим: $($cfg.Name)")
    $null = $sb.AppendLine("Пороги: Δv >= $($cfg.SlipThresholdKmh) км/ч | ΔI/Iср >= $($cfg.ImbalancePct)% | T масла >= $($cfg.OilWarnC) C | T воды >= $($cfg.WaterWarnC) C | тренд $($cfg.TrendSteps) шага")
    $null = $sb.AppendLine("")
    $null = $sb.AppendLine("1. БОКСОВАНИЕ: $(Format-Window $slipEvents)")
    foreach ($e in $slipEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
    if ($slipEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить противобоксовочную защиту и подачу песка.") }
    $null = $sb.AppendLine("")
    $null = $sb.AppendLine("2. ПЕРЕКОС ТОКОВ ТЭД: $(Format-Window $imbEvents)")
    foreach ($e in $imbEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
    if ($imbEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить контакты, шунты и щёточно-коллекторный узел ТЭД.") }
    $null = $sb.AppendLine("")
    $null = $sb.AppendLine("3. ПЕРЕГРЕВ (МАСЛО / ВОДА): $(Format-Window $heatEvents)")
    foreach ($e in $heatEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
    if ($heatEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить охлаждение дизеля и ограничение мощности.") }
    $null = $sb.AppendLine("")
    $typesCount = 0
    if ($slipEvents.Count -gt 0) { $typesCount++ }
    if ($imbEvents.Count -gt 0)  { $typesCount++ }
    if ($heatEvents.Count -gt 0) { $typesCount++ }
    $null = $sb.AppendLine("ИТОГО ВЫЯВЛЕНО ТИПОВ СОБЫТИЙ: $typesCount из 3.")

    return @{
        Text      = $sb.ToString()
        SlipCount = $slipEvents.Count
        ImbCount  = $imbEvents.Count
        HeatCount = $heatEvents.Count
        TotalRows = $rows.Count
    }
}

function Show-Diff($prev, $curr) {
    if ($null -eq $prev) { return }
    Write-Host ""
    Write-Host ("БЫЛО -> СТАЛО:  отсч. {0}->{1} | боксов. {2}->{3} | перекос {4}->{5} | перегрев {6}->{7}" -f `
        $prev.TotalRows, $curr.TotalRows, $prev.SlipCount, $curr.SlipCount, `
        $prev.ImbCount, $curr.ImbCount, $prev.HeatCount, $curr.HeatCount) -ForegroundColor Cyan
}

function Save-Report([string]$text, [string]$sourceName, [int]$rowCount) {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $hdr = "ОТЧЁТ АНАЛИЗАТОРА ПАРАМЕТРОВ МСУ-Т`r`nИсточник данных: $sourceName ($rowCount отсчётов)`r`n`r`n"
    [System.IO.File]::WriteAllText($reportPath, ($hdr + $text), $utf8)
}

function Prompt-Preset {
    Write-Host "Выберите пресет порогов:" -ForegroundColor Yellow
    Write-Host "  1 - Стандартный  (Δv>=2.5, ΔI>=10%, масло>=90, вода>=92, тренд 3)"
    Write-Host "  2 - Строгий      (Δv>=1.8, ΔI>=7%,  масло>=86, вода>=88, тренд 2)"
    Write-Host "  3 - Критический  (Δv>=5.0, ΔI>=15%, масло>=93, вода>=94, тренд 3)"
    $k = (Read-Host "Пресет (1-3)").Trim()
    if ($PRESETS.ContainsKey($k)) { return (Copy-Cfg $PRESETS[$k]) }
    return $null
}

function Prompt-CustomCfg($baseCfg) {
    $c = Copy-Cfg $baseCfg
    $c.Name = "Свои параметры"
    Write-Host "Введите свои пороги (Enter — оставить указанное значение):" -ForegroundColor Yellow
    $c.SlipThresholdKmh = Parse-Num (Read-Host "  Δv боксования, км/ч [$($c.SlipThresholdKmh)]") $c.SlipThresholdKmh
    $c.ImbalancePct     = Parse-Num (Read-Host "  Перекос токов ТЭД, % [$($c.ImbalancePct)]")     $c.ImbalancePct
    $c.OilWarnC         = Parse-Num (Read-Host "  Порог T масла, C [$($c.OilWarnC)]")             $c.OilWarnC
    $c.WaterWarnC       = Parse-Num (Read-Host "  Порог T воды, C [$($c.WaterWarnC)]")            $c.WaterWarnC
    $c.TrendSteps       = [int](Parse-Num (Read-Host "  Шагов роста для тренда [$($c.TrendSteps)]") $c.TrendSteps)
    return $c
}

# --- Инициализация ---
$currentCsv = $defaultCsv
$sourceName = [System.IO.Path]::GetFileName($currentCsv)
$rows = Load-LogRows $currentCsv
$cfg = Copy-Cfg $PRESETS["1"]

# Автоматический режим (без меню)
if ($NoMenu) {
    $res = Run-Analysis $rows $cfg $sourceName
    Write-Host $res.Text
    Save-Report $res.Text $sourceName $rows.Count
    exit 0
}

# --- Стартовый экран (без готовых расчётов!) ---
$result = $null
while ($null -eq $result) {
    Clear-ScreenSafe
    Show-Header $sourceName $rows.Count
    Write-Host "Задайте параметры анализа перед расчётом:" -ForegroundColor Yellow
    Write-Host "  1 - Выбрать готовый пресет порогов"
    Write-Host "  2 - Ввести свои пороги вручную"
    Write-Host "  3 - Загрузить другой CSV-файл"
    Write-Host "  0 - Выход"
    $startChoice = (Read-Host "Выберите пункт (0-3)").Trim()

    switch ($startChoice) {
        "1" {
            Clear-ScreenSafe
            Show-Header $sourceName $rows.Count
            $chosen = Prompt-Preset
            if ($null -ne $chosen) {
                $cfg = $chosen
                $result = Run-Analysis $rows $cfg $sourceName
            }
        }
        "2" {
            Clear-ScreenSafe
            Show-Header $sourceName $rows.Count
            $cfg = Prompt-CustomCfg $cfg
            $result = Run-Analysis $rows $cfg $sourceName
        }
        "3" {
            $newPath = (Read-Host "Путь к CSV (или перетащите файл сюда)").Trim().Trim('"')
            if ($newPath -and (Test-Path $newPath)) {
                $loaded = Load-LogRows $newPath
                if ($loaded.Count -gt 0) {
                    $currentCsv = (Resolve-Path $newPath).Path
                    $sourceName = [System.IO.Path]::GetFileName($currentCsv)
                    $rows = $loaded
                }
            } else {
                Write-Host "Файл не найден." -ForegroundColor Red
                Start-Sleep -Milliseconds 900
            }
        }
        "0" { exit 0 }
    }
}

# --- Рабочий цикл с очисткой экрана ---
$prev = $null
$statusMsg = ""
while ($true) {
    Clear-ScreenSafe
    Show-Header $sourceName $rows.Count
    Write-Host $result.Text
    Show-Diff $prev $result
    if ($statusMsg) {
        Write-Host ""
        Write-Host $statusMsg -ForegroundColor Green
        $statusMsg = ""
    }

    Write-Host ""
    Write-Host "----------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  1 - Сменить пресет   2 - Свои пороги   3 - Добавить отсчёт"
    Write-Host "  4 - Другой CSV       5 - Сохранить     0 - Выход"
    $choice = (Read-Host "Действие (0-5)").Trim()

    switch ($choice) {
        "1" {
            Clear-ScreenSafe
            Show-Header $sourceName $rows.Count
            $chosen = Prompt-Preset
            if ($null -ne $chosen) {
                $prev = $result
                $cfg = $chosen
                $result = Run-Analysis $rows $cfg $sourceName
            }
        }
        "2" {
            Clear-ScreenSafe
            Show-Header $sourceName $rows.Count
            $prev = $result
            $cfg = Prompt-CustomCfg $cfg
            $result = Run-Analysis $rows $cfg $sourceName
        }
        "3" {
            Clear-ScreenSafe
            Show-Header $sourceName $rows.Count
            $nextTime = if ($rows.Count -gt 0) { $rows[$rows.Count - 1].time_s + 5 } else { 0 }
            Write-Host "Новый контрольный отсчёт (Enter — по умолчанию):" -ForegroundColor Yellow
            $tIn  = [int](Parse-Num (Read-Host "  Время, с [$nextTime]") $nextTime)
            $vRef = Parse-Num (Read-Host "  Эталон скорости, км/ч [45]") 45
            $v1   = Parse-Num (Read-Host "  Скорость оси 1, км/ч [$vRef]") $vRef
            $v2   = Parse-Num (Read-Host "  Скорость оси 2, км/ч [$vRef]") $vRef
            $i1   = Parse-Num (Read-Host "  Ток ТЭД1, А [500]") 500
            $i2   = Parse-Num (Read-Host "  Ток ТЭД2, А [500]") 500
            $tOil = Parse-Num (Read-Host "  Температура масла, C [82]") 82
            $tWat = Parse-Num (Read-Host "  Температура воды, C [84]") 84
            $prev = $result
            $rows.Add([PSCustomObject]@{
                time_s = $tIn; speed_ref_kmh = $vRef; speed_axle1_kmh = $v1; speed_axle2_kmh = $v2
                diesel_rpm = 700; gen_voltage_v = 520; ted1_current_a = $i1; ted2_current_a = $i2
                oil_temp_c = $tOil; water_temp_c = $tWat
            })
            $sourceName = "$([System.IO.Path]::GetFileName($currentCsv)) + ручной ввод"
            $result = Run-Analysis $rows $cfg $sourceName
        }
        "4" {
            $newPath = (Read-Host "Путь к CSV (или перетащите файл сюда)").Trim().Trim('"')
            if ($newPath -and (Test-Path $newPath)) {
                $loaded = Load-LogRows $newPath
                if ($loaded.Count -gt 0) {
                    $prev = $result
                    $currentCsv = (Resolve-Path $newPath).Path
                    $sourceName = [System.IO.Path]::GetFileName($currentCsv)
                    $rows = $loaded
                    $result = Run-Analysis $rows $cfg $sourceName
                } else {
                    $statusMsg = "Ошибка: файл пуст."
                }
            } else {
                $statusMsg = "Файл не найден."
            }
        }
        "5" {
            Save-Report $result.Text $sourceName $rows.Count
            $statusMsg = "Отчёт сохранён в: $reportPath"
        }
        "0" { exit 0 }
    }
}

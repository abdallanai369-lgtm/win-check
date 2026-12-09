@echo off
setlocal EnableExtensions
title Windows Full System Check
chcp 65001 >nul 2>&1
color 07
cls
echo.
echo  ==========================================================
echo    Windows Full System Check  -  v1.0
echo    Read-only scan. Nothing on your PC is changed.
echo  ==========================================================
echo.

set "ADMIN="
fltmc >nul 2>&1
if not errorlevel 1 set "ADMIN=1"
if not defined ADMIN (
  net session >nul 2>&1
  if not errorlevel 1 set "ADMIN=1"
)
if not defined ADMIN (
  echo  Administrator rights are needed for a full scan.
  echo  A Windows prompt will appear in a moment - click YES.
  echo.
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  if errorlevel 1 (
    echo.
    echo  Could not open the administrator window.
    echo  Right-click this file and pick "Run as administrator".
    echo.
    pause
  )
  exit /b
)

set "SELF=%~f0"
set "PSFILE=%TEMP%\WinCheckScript.ps1"
echo  Preparing ...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$m='@@PS'+'_BODY@@';$t=[IO.File]::ReadAllText('%SELF%');$i=$t.LastIndexOf($m);if($i -lt 0){Write-Host 'ERROR: script body not found';exit 2};[IO.File]::WriteAllText('%PSFILE%',$t.Substring($i+$m.Length),(New-Object System.Text.UTF8Encoding($true)))"
if errorlevel 1 goto :badprep

powershell -NoProfile -ExecutionPolicy Bypass -File "%PSFILE%"
set "RC=%ERRORLEVEL%"
del "%PSFILE%" >nul 2>&1
if not "%RC%"=="0" goto :runfail
exit /b 0

:badprep
echo.
echo  Could not prepare the scan. Make sure PowerShell is available
echo  and that this file was not modified.
echo.
pause
exit /b 2

:runfail
echo.
echo  The scan stopped with an error (code %RC%).
echo  If a report file was created, it is still on your Desktop.
echo.
pause
exit /b 3

@@PS_BODY@@
# =====================================================================
#  Windows Full System Check - report generator
#  Read-only diagnostics. Nothing on the system is changed.
# =====================================================================

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference    = 'SilentlyContinue'
$WarningPreference     = 'SilentlyContinue'
$ConfirmPreference     = 'None'

$ScriptVer = '1.1'
$StartTime = Get-Date
$IsAdmin   = $false
try {
    $IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }
$DeepRan = $false

# Safety net: one failing check must never stop the whole report.
trap {
    Write-Host ('  [warn] ' + $_.Exception.Message)
    continue
}

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------- helpers

function Get-ReportFolder {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmm'
    $name  = 'SystemCheck-' + $env:COMPUTERNAME + '-' + $stamp
    $cands = New-Object System.Collections.ArrayList
    try { $d = [Environment]::GetFolderPath('Desktop'); if ($d) { [void]$cands.Add($d) } } catch { }
    [void]$cands.Add((Join-Path $env:USERPROFILE 'Desktop'))
    [void]$cands.Add((Join-Path $env:USERPROFILE 'Documents'))
    [void]$cands.Add('C:\Users\Public\Desktop')
    [void]$cands.Add($env:TEMP)
    foreach ($c in $cands) {
        try {
            if (-not (Test-Path -LiteralPath $c)) { New-Item -ItemType Directory -Path $c -Force | Out-Null }
            $p = Join-Path $c $name
            New-Item -ItemType Directory -Path $p -Force | Out-Null
            if (Test-Path -LiteralPath $p) { return $p }
        } catch { }
    }
    return $env:TEMP
}

# ---------- output folder and report path ----------
$OutDir = Get-ReportFolder
if (-not $OutDir) { $OutDir = $env:TEMP }
if (-not $OutDir) { $OutDir = $env:SystemRoot }
if (-not $OutDir) { $OutDir = 'C:\Windows\Temp' }
$ReportPath = Join-Path $OutDir 'SystemCheck-Report.txt'

function Section([string]$title) {
    $s = @{ Title = $title; Lines = (New-Object System.Collections.Generic.List[string]) }
    [void]$script:Sections.Add($s)
    $script:Cur = $s
}
function L([string]$text) {
    if ($script:Cur) { $script:Cur.Lines.Add([string]$text) }
}
function KV([string]$k, $v) {
    if ($null -eq $v) { $v = '-' }
    $s = [string]$v
    if ($s.Trim() -eq '') { $s = '-' }
    $script:Cur.Lines.Add(('  {0,-24}: {1}' -f $k, $s))
}
function Issue([string]$sev, [string]$text) {
    [void]$Issues.Add(@{ Sev = $sev; Text = $text })
}
function Progress([int]$n, [int]$total, [string]$label) {
    Write-Host ('  [{0}/{1}] {2}' -f $n, $total, $label)
}
function MBText($v) {
    if ($null -eq $v) { return 'n/a' }
    if ([double]$v -lt 0) { return 'n/a' }
    return ('{0:N1} MB' -f [double]$v)
}
function GB($bytes) {
    if ($null -eq $bytes) { return '0' }
    return ('{0:N1} GB' -f ([double]$bytes / 1GB))
}

# Runs a native command through cmd.exe with real file redirection,
# then decodes the bytes the way the tool actually wrote them.
function Run-Native([string]$commandLine, [int]$timeoutMinutes) {
    $out = Join-Path $env:TEMP ('wc_' + [Guid]::NewGuid().ToString('N') + '.txt')
    $arg = '/c ' + $commandLine + ' > "' + $out + '" 2>&1'
    $code = -99
    try {
        $p = Start-Process -FilePath $env:ComSpec -ArgumentList $arg -NoNewWindow -PassThru -ErrorAction Stop
        if ($timeoutMinutes -gt 0) {
            if (-not $p.WaitForExit($timeoutMinutes * 60000)) { try { $p.Kill() } catch { }; $code = -1 }
            else { $p.WaitForExit(); $code = $p.ExitCode }
        } else {
            $p.WaitForExit()
            $code = $p.ExitCode
        }
    } catch { $code = -98 }
    $text = ''
    try {
        if (Test-Path -LiteralPath $out) {
            $bytes = [IO.File]::ReadAllBytes($out)
            $text = [Text.Encoding]::UTF8.GetString($bytes)
            if ($text.IndexOf([char]0xFFFD) -ge 0) {
                try {
                    $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
                    $text = $oem.GetString($bytes)
                } catch { }
            }
            Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    return @{ Code = $code; Text = $text }
}

function Tail-Lines([string]$text, [int]$n) {
    if (-not $text) { return '' }
    $arr = $text -split "`r?`n" | Where-Object { $_.Trim() -ne '' }
    if ($arr.Count -le $n) { return ($arr -join ' | ') }
    return (($arr | Select-Object -Last $n) -join ' | ')
}

# Timed yes/no prompt: returns $default when the user does not answer in time.
function Read-YesNo([string]$prompt, [int]$timeoutSec, [string]$default) {
    Write-Host ''
    Write-Host ('  ' + $prompt) -NoNewline
    try {
        if ([Console]::IsInputRedirected) { Write-Host ('  [' + $default + ']'); return $default }
    } catch { return $default }
    $end = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $end) {
        $has = $false
        try { $has = [Console]::KeyAvailable } catch { return $default }
        if ($has) {
            $k = [Console]::ReadKey($true)
            Write-Host (' ' + $k.KeyChar)
            return ([string]$k.KeyChar).ToUpper()
        }
        Start-Sleep -Milliseconds 120
    }
    Write-Host ('  (no answer -> ' + $default + ')')
    return $default
}

$Sections = New-Object System.Collections.ArrayList
$Issues   = New-Object System.Collections.ArrayList
$Cur      = $null

# =====================================================================
Write-Host ''
Write-Host '  ============================================'
Write-Host '   Windows Full System Check  -  v' -NoNewline
Write-Host $ScriptVer
Write-Host '   Read-only scan. Nothing is changed.'
Write-Host '  ============================================'
Write-Host ''

# ------------------------------------------------------------ 1  system
Progress 1 16 'System information'
Section '1) معلومات النظام'

$os   = Get-CimInstance Win32_OperatingSystem
$cs   = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
$bb   = Get-CimInstance Win32_BaseBoard
$cpu  = Get-CimInstance Win32_Processor | Select-Object -First 1
$cv   = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

KV 'Manufacturer'  $cs.Manufacturer
KV 'Model'         $cs.Model
KV 'Serial number' $bios.SerialNumber
KV 'Motherboard'   (([string]$bb.Manufacturer + ' / ' + [string]$bb.Product).Trim(' /'))
KV 'BIOS version'  $bios.SMBIOSBIOSVersion
if ($bios.ReleaseDate) { KV 'BIOS date' $bios.ReleaseDate.ToString('yyyy-MM-dd') } else { KV 'BIOS date' '-' }
if ($cpu) {
    KV 'CPU' ((($cpu.Name -replace '\s+', ' ').Trim()))
    KV 'Cores / threads' ('{0} / {1}' -f $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors)
    KV 'Max clock' ('{0} MHz' -f $cpu.MaxClockSpeed)
}
KV 'RAM installed' (GB $cs.TotalPhysicalMemory)
KV 'OS'            $os.Caption
KV 'Release'       $cv.DisplayVersion
KV 'Build'         ('{0}.{1}' -f $os.BuildNumber, $cv.UBR)
KV 'Architecture'  $os.OSArchitecture
if ($os.InstallDate) { KV 'Installed on' $os.InstallDate.ToString('yyyy-MM-dd') } else { KV 'Installed on' '-' }
if ($os.LastBootUpTime) { KV 'Last boot' $os.LastBootUpTime.ToString('yyyy-MM-dd HH:mm') } else { KV 'Last boot' '-' }
$uptime = New-TimeSpan -Seconds 0
if ($os.LastBootUpTime) { $uptime = (Get-Date) - $os.LastBootUpTime }
KV 'Uptime' ('{0} days {1} h {2} min' -f $uptime.Days, $uptime.Hours, $uptime.Minutes)
if ($uptime.Days -ge 21) { Issue 'منخفض' ('الجهاز شغال من غير إعادة تشغيل من ' + $uptime.Days + ' يوم - يفضل Restart') }
KV 'Time zone'  (Get-TimeZone).Id
KV 'Locale'     (Get-Culture).Name
KV 'System drive' $env:SystemDrive
KV 'Run as admin' $IsAdmin
KV 'PowerShell' $PSVersionTable.PSVersion.ToString()

$gpus = Get-CimInstance Win32_VideoController
foreach ($g in $gpus) {
    KV ('GPU') ((($g.Name) + ' | driver ' + $g.DriverVersion + ' | ' + $g.DriverDate).Trim())
}

# activation
$actText = '-'
$act = $null
try {
    $act = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" |
        Where-Object { $_.ApplicationID -eq '55c92734-d682-4d71-983e-d6ec3f16059f' } |
        Select-Object -First 1
} catch { }
if ($act) {
    $ls = [int]$act.LicenseStatus
    if ($ls -eq 1) { $actText = 'Licensed (activated)' }
    elseif ($ls -eq 0) { $actText = 'Unlicensed' }
    elseif ($ls -eq 5) { $actText = 'Notification (not activated)' }
    elseif ($ls -eq 6) { $actText = 'Extended grace' }
    else { $actText = ('Status code ' + $ls) }
    if ($ls -ne 1) { Issue 'متوسط' ('نسخة ويندوز مش متفعلة: ' + $actText) }
}
KV 'Windows licence' $actText

$sbText = 'not available'
try {
    $sb = Confirm-SecureBootUEFI -ErrorAction Stop
    if ($sb) { $sbText = 'Enabled' } else { $sbText = 'Disabled' }
} catch { $sbText = 'Legacy BIOS or unavailable' }
KV 'Secure Boot' $sbText

$tpmText = 'not present'
try {
    $tpm = Get-CimInstance -Namespace 'root\cimv2\security\microsofttpm' -ClassName Win32_Tpm -ErrorAction Stop
    if ($tpm) { $tpmText = ('spec ' + ($tpm.SpecVersion -replace '\s+', ' ').Trim() + ' | enabled: ' + $tpm.IsEnabled_InitialValue) }
} catch { }
KV 'TPM' $tpmText

$domain = $cs.Domain
if ($cs.PartOfDomain) { KV 'Domain' $domain } else { KV 'Workgroup' $domain }

# ------------------------------------------------------------ 2  storage
Progress 2 16 'Disks and volumes'
Section '2) الأقراص والتخزين'

$vols = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3'
L '  Volumes:'
foreach ($v in $vols) {
    $sizeGB = 0.0; $freeGB = 0.0; $pct = 0.0
    if ($v.Size) { $sizeGB = [double]$v.Size / 1GB }
    if ($v.FreeSpace) { $freeGB = [double]$v.FreeSpace / 1GB }
    if ($sizeGB -gt 0) { $pct = 100.0 * $freeGB / $sizeGB }
    L ('    {0} {1,-16} {2,-5} total {3,8:N1} GB   free {4,8:N1} GB  ({5,3:N0}%)' -f $v.DeviceID, [string]$v.VolumeName, [string]$v.FileSystem, $sizeGB, $freeGB, $pct)
    if ($sizeGB -gt 0) {
        if ($pct -lt 8 -or $freeGB -lt 5) {
            Issue 'عالي' ('مساحة القرص ' + $v.DeviceID + ' على وشك تخلص: متاح ' + ('{0:N1}' -f $freeGB) + ' GB من ' + ('{0:N1}' -f $sizeGB) + ' GB')
        } elseif ($pct -lt 15) {
            Issue 'منخفض' ('مساحة القرص ' + $v.DeviceID + ' قليلة: متاح ' + ('{0:N1}' -f $freeGB) + ' GB')
        }
    }
}

$disks = Get-PhysicalDisk
if ($disks) {
    L ''
    L '  Physical disks:'
    foreach ($d in $disks) {
        KV ('Disk ' + $d.DeviceId) ('{0} | {1} | {2} | Health: {3} | {4}' -f $d.FriendlyName, $d.MediaType, (GB $d.Size), $d.HealthStatus, (($d.OperationalStatus | ForEach-Object { [string]$_ }) -join ','))
        if ([string]$d.HealthStatus -ne 'Healthy') {
            Issue 'عالي' ('حالة القرص الفيزيائي مش سليمة: ' + $d.FriendlyName + ' -> ' + $d.HealthStatus)
        }
    }
    try {
        $rcs = $disks | Get-StorageReliabilityCounter
        foreach ($r in $rcs) {
            KV ('Wear/Temp ' + $r.DeviceId) ('wear {0}% | temp {1}C | read errors {2} | write errors {3} | power-on {4} h' -f $r.Wear, $r.Temperature, $r.ReadErrorsTotal, $r.WriteErrorsTotal, $r.PowerOnHours)
            if ($r.Wear -and [int]$r.Wear -ge 80) { Issue 'عالي' ('عمر القرص الاستهلاكي (SSD wear) وصل ' + $r.Wear + '% على القرص رقم ' + $r.DeviceId) }
            if ($r.ReadErrorsTotal -and [double]$r.ReadErrorsTotal -gt 0) { Issue 'متوسط' ('القرص رقم ' + $r.DeviceId + ' سجل أخطاء قراءة (' + $r.ReadErrorsTotal + ')') }
        }
    } catch { }
}

try {
    $smart = Get-CimInstance -Namespace 'root\wmi' -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop
    foreach ($s in $smart) {
        KV ('SMART ' + $s.InstanceName) ('predict failure: ' + $s.PredictFailure)
        if ($s.PredictFailure) { Issue 'عالي' ('SMART بيتوقع فشل قرص: ' + $s.InstanceName) }
    }
} catch { KV 'SMART' 'not reported by the controller' }

try {
    $dv = Get-Disk
    foreach ($d in $dv) { KV ('Partition style ' + $d.Number) ('{0} | {1} | {2} | {3}' -f $d.PartitionStyle, $d.BusType, $d.HealthStatus, (GB $d.Size)) }
} catch { }

$dirty = Run-Native ('fsutil dirty query ' + $env:SystemDrive) 0
KV 'Dirty bit' (('exit ' + $dirty.Code))
if ($dirty.Code -eq 1) { Issue 'عالي' 'القرص C عليه علامة Dirty - محتاج chkdsk /f وإعادة تشغيل' }

$pf = Get-CimInstance Win32_PageFileUsage
foreach ($p in $pf) { KV 'Page file' ($p.Name + ' | ' + $p.AllocatedBaseSize + ' MB allocated | peak ' + $p.PeakUsage + ' MB') }

# ------------------------------------------------------------ 3  memory
Progress 3 16 'Memory'
Section '3) الذاكرة (RAM)'

$mem = Get-CimInstance Win32_PhysicalMemory
$arr = Get-CimInstance Win32_PhysicalMemoryArray
$memTotal = 0
if ($mem) { $memTotal = ($mem | Measure-Object -Property Capacity -Sum).Sum }
KV 'Total' (GB $memTotal)
if ($arr) { KV 'Slots used' ('{0} of {1}' -f (@($mem)).Count, $arr.MemoryDevices) }
if ($mem) {
    foreach ($m in $mem) {
        KV ('Slot ' + [string]$m.DeviceLocator) ('{0:N0} GB @ {1} MHz | {2} | {3}' -f ([double]$m.Capacity / 1GB), $m.Speed, $m.Manufacturer, $m.PartNumber)
    }
    $speeds = $mem | Select-Object -ExpandProperty Speed -Unique
    if (($speeds | Measure-Object).Count -gt 1) { Issue 'منخفض' 'شرائح الرام بسرعات مختلفة - ممكن تسبب عدم استقرار' }
}
# "Available" includes standby/cached memory, so it does not cry wolf on a healthy PC.
$availMB = $null
try { $availMB = [double](Get-Counter '\Memory\Available MBytes' -ErrorAction Stop).CounterSamples[0].CookedValue } catch { }
$totalMB = 0
if ($os.TotalVisibleMemorySize) { $totalMB = [double]$os.TotalVisibleMemorySize / 1KB }
$freePct = 0.0
if ($availMB) {
    KV 'Available now' ('{0:N0} MB' -f $availMB)
    if ($totalMB -gt 0) { $freePct = 100.0 * $availMB / $totalMB }
    KV 'Available percent' ('{0:N0}%' -f $freePct)
} else {
    KV 'Available now' (GB ([double]$os.FreePhysicalMemory * 1KB))
    if ($os.TotalVisibleMemorySize -gt 0) { $freePct = 100.0 * $os.FreePhysicalMemory / $os.TotalVisibleMemorySize }
    KV 'Available percent' ('{0:N0}%' -f $freePct)
}
if ($freePct -gt 0 -and $freePct -lt 8) { Issue 'متوسط' ('الذاكرة المتاحة قليلة دلوقتي (' + ('{0:N0}' -f $freePct) + '%) - في برامج كتير شغالة') }
KV 'Commit limit' (GB ([double]$os.TotalVirtualMemorySize * 1KB))

try {
    $md = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-MemoryDiagnostics-Results' } -MaxEvents 3 -ErrorAction Stop
    foreach ($e in $md) {
        KV 'Diagnostic result' ($e.TimeCreated.ToString('yyyy-MM-dd') + ' | ' + (($e.Message -replace '\s+', ' ').Trim()))
    }
} catch { KV 'Diagnostic result' 'never run (mdsched.exe)' }

# ------------------------------------------------------------ 4  stability
Progress 4 16 'Stability and crashes'
Section '4) الاستقرار وإغلاق غير طبيعي'

$since30 = (Get-Date).AddDays(-30)

$kp = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41; StartTime = $since30 } -MaxEvents 3000 -ErrorAction SilentlyContinue
$bc = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; StartTime = $since30 } -MaxEvents 3000 -ErrorAction SilentlyContinue
$ud = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 6008; StartTime = $since30 } -MaxEvents 3000 -ErrorAction SilentlyContinue

KV 'Power loss / crash (41)' ((@($kp)).Count.ToString() + ' in 30 days')
KV 'Bug check / BSOD (1001)'    ((@($bc)).Count.ToString() + ' in 30 days')
KV 'Dirty shutdown (6008)' ((@($ud)).Count.ToString() + ' in 30 days')

if ((@($kp)).Count -gt 0) {
    foreach ($e in (@($kp) | Select-Object -First 3)) { KV '  last 41' $e.TimeCreated.ToString('yyyy-MM-dd HH:mm') }
    Issue 'عالي' ('الجهاز اتقفل من غير shutdown سليم ' + (@($kp)).Count + ' مرة في آخر 30 يوم (Event 41) - غالباً كهرباء أو باور أو تعليق')
}
if ((@($bc)).Count -gt 0) {
    foreach ($e in (@($bc) | Select-Object -First 5)) {
        KV '  BSOD' ($e.TimeCreated.ToString('yyyy-MM-dd HH:mm') + ' | ' + (($e.Message -replace '\s+', ' ').Trim()))
    }
    Issue 'عالي' ('في BSOD مسجل ' + (@($bc)).Count + ' مرة في آخر 30 يوم - محتاج نقرا الكود')
}
if ((@($ud)).Count -gt 0) {
    Issue 'متوسط' ('إغلاق غير متوقع مسجل ' + (@($ud)).Count + ' مرة في آخر 30 يوم')
}

$appErr = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $since30 } -MaxEvents 3000 -ErrorAction SilentlyContinue
if ($appErr) {
    L ''
    L '  Most frequent crashing apps (30 days):'
    $groups = @($appErr) | Group-Object -Property { $_.Properties[0].Value } | Sort-Object Count -Descending | Select-Object -First 6
    foreach ($g in $groups) {
        $nm = [string]$g.Name
        if (-not $nm) { $nm = 'unknown' }
        L ('    {0,4}x  {1}' -f $g.Count, $nm)
        if ($g.Count -ge 3) { Issue 'منخفض' ('برنامج بيعمل crash متكرر: ' + $nm + ' (' + $g.Count + ' مرات في 30 يوم)') }
    }
}

$restore = $null
try { $restore = Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object CreationTime -Descending | Select-Object -First 1 } catch { }
if ($restore) { KV 'Last restore point' ($restore.CreationTime) } else { KV 'Last restore point' 'none found / system protection off'; Issue 'منخفض' 'مفيش نقطة استعادة (System Restore) - يفيد تشغيلها قبل أي تعديل' }

# ------------------------------------------------------------ 5  event log
Progress 5 16 'Event log summary'
Section '5) أهم الأخطاء في سجل الأحداث (7 أيام)'

$since7 = (Get-Date).AddDays(-7)
$sysEvt = Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since7 } -MaxEvents 4000 -ErrorAction SilentlyContinue | Where-Object { $_.Level -le 2 }
$appEvt = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since7 } -MaxEvents 4000 -ErrorAction SilentlyContinue | Where-Object { $_.Level -le 2 }

$allEvt = @()
if ($sysEvt) { $allEvt += @($sysEvt) }
if ($appEvt) { $allEvt += @($appEvt) }
KV 'Errors last 7 days' $allEvt.Count

if ($allEvt.Count -gt 0) {
    $grouped = $allEvt | Group-Object -Property { ([string]$_.ProviderName + ' | ' + [string]$_.Id) } | Sort-Object Count -Descending | Select-Object -First 15
    L ''
    L '  Count | Provider | Event ID | Last seen'
    foreach ($g in $grouped) {
        $first = $g.Group | Sort-Object TimeCreated -Descending | Select-Object -First 1
        $msg = ''
        try { $msg = (($first.Message -replace '\s+', ' ').Trim()) } catch { }
        if ($msg.Length -gt 140) { $msg = $msg.Substring(0, 140) + '...' }
        L ('  {0,5} | {1} | {2}' -f $g.Count, [string]$g.Name, $first.TimeCreated.ToString('MM-dd HH:mm'))
        if ($msg) { L ('        ' + $msg) }
    }
} else {
    L '  مفيش أخطاء مسجلة في آخر 7 أيام.'
}

# ------------------------------------------------------------ 6  services
Progress 6 16 'Services'
Section '6) الخدمات'

$svcKey = @('wuauserv', 'bits', 'WinDefend', 'wscsvc', 'mpssvc', 'Dhcp', 'Dnscache', 'LanmanWorkstation', 'AudioSrv', 'Spooler', 'W32Time', 'EventLog', 'Schedule', 'RpcSs', 'Themes', 'CryptSvc', 'TrustedInstaller')
L '  Key services:'
foreach ($k in $svcKey) {
    $s = Get-Service -Name $k -ErrorAction SilentlyContinue
    if ($s) {
        KV ('  ' + $k) ((('{0}' -f $s.Status) + ' / ' + [string]$s.StartType))
        if ($s.Status -ne 'Running' -and $s.StartType -eq 'Automatic') {
            Issue 'متوسط' ('خدمة أساسية متوقفة: ' + $k + ' (' + $s.DisplayName + ')')
        }
    }
}

$autoStopped = Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.StartType -eq 'Automatic' -and $_.Status -ne 'Running' }
KV 'Auto services stopped' ((@($autoStopped)).Count)
if ($autoStopped) {
    foreach ($s in (@($autoStopped) | Select-Object -First 20)) {
        L ('    - {0} ({1})' -f $s.Name, $s.DisplayName)
    }
    if ((@($autoStopped)).Count -gt 20) { L ('    ... and ' + ((@($autoStopped)).Count - 20) + ' more') }
}

$failSvc = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 7000, 7009, 7011, 7024, 7031, 7034; StartTime = $since7 } -MaxEvents 500 -ErrorAction SilentlyContinue
if ($failSvc) {
    L ''
    L '  Service failures in last 7 days:'
    foreach ($e in (@($failSvc) | Select-Object -First 8)) {
        $m = (($e.Message -replace '\s+', ' ').Trim())
        if ($m.Length -gt 130) { $m = $m.Substring(0, 130) + '...' }
        L ('    ' + $e.TimeCreated.ToString('MM-dd HH:mm') + ' [' + $e.Id + '] ' + $m)
    }
}

# ------------------------------------------------------------ 7  startup
Progress 7 16 'Startup programs'
Section '7) برامج بدء التشغيل'

$runKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
)
$startCount = 0
foreach ($rk in $runKeys) {
    try {
        $props = Get-ItemProperty -Path $rk -ErrorAction Stop
        if ($props) {
            $props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object {
                $startCount = $startCount + 1
                $val = [string]$_.Value
                if ($val.Length -gt 90) { $val = $val.Substring(0, 90) + '...' }
                L ('    [' + ($rk -replace '^.*\\', '') + '] ' + $_.Name + ' = ' + $val)
            }
        }
    } catch { }
}
$startFolders = @((Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'), (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Startup'))
foreach ($sf in $startFolders) {
    try {
        Get-ChildItem -LiteralPath $sf -ErrorAction Stop | Where-Object { -not $_.PSIsContainer } | ForEach-Object {
            $startCount = $startCount + 1
            L ('    [Startup folder] ' + $_.Name)
        }
    } catch { }
}
KV 'Startup entries' $startCount
if ($startCount -gt 20) { Issue 'منخفض' ('عدد برامج بدء التشغيل كبير (' + $startCount + ') - بيبطأ الإقلاع') }

# ------------------------------------------------------------ 8  updates
Progress 8 16 'Windows Update'
Section '8) تحديثات ويندوز'

$hf = Get-HotFix -ErrorAction SilentlyContinue | Sort-Object InstalledOn -Descending
if ($hf) {
    KV 'Updates found' ((@($hf)).Count)
    foreach ($h in (@($hf) | Select-Object -First 8)) {
        $dt = '-'
        if ($h.InstalledOn) { $dt = $h.InstalledOn.ToString('yyyy-MM-dd') }
        L ('    ' + $h.HotFixID + ' | ' + $dt + ' | ' + $h.Description)
    }
    $newest = (@($hf) | Select-Object -First 1).InstalledOn
    if ($newest) {
        $age = ((Get-Date) - $newest).Days
        KV 'Newest update age' ($age.ToString() + ' days')
        if ($age -gt 60) { Issue 'متوسط' ('آخر تحديث ويندوز من ' + $age + ' يوم - محتاج تشوف Windows Update') }
    }
}

foreach ($s in @('wuauserv', 'BITS', 'UsoSvc')) {
    $sv = Get-Service -Name $s -ErrorAction SilentlyContinue
    if ($sv) { KV ('Service ' + $s) ('{0} / {1}' -f $sv.Status, $sv.StartType) }
}

$pending = @()
$wuKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
if (Test-Path $wuKey) { $pending += 'WindowsUpdate\RebootRequired' }
$cbsKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
if (Test-Path $cbsKey) { $pending += 'CBS RebootPending' }
$pfr = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue)
if ($pfr) { $pending += 'PendingFileRenameOperations' }
$updExe = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Updates' -Name UpdateExeVolatile -ErrorAction SilentlyContinue)
if ($updExe -and $updExe.UpdateExeVolatile -ne 0) { $pending += 'UpdateExeVolatile' }
if ($pending.Count -gt 0) {
    KV 'Pending reboot' ($pending -join ' , ')
    Issue 'متوسط' ('في تحديثات مستنية إعادة تشغيل (' + ($pending -join ' , ') + ') - اعمل Restart')
} else {
    KV 'Pending reboot' 'none'
}

if ($IsAdmin) {
    $dism = Run-Native 'DISM /Online /Cleanup-Image /CheckHealth' 20
    KV 'Component store' ('exit ' + $dism.Code + ' | ' + (Tail-Lines $dism.Text 3))
    # Judge by the output text first; the exit code can come back empty on some PCs.
    $dText = [string]$dism.Text
    $dBad  = ($dText -match 'is repairable|is not repairable|corruption was detected|Error: [0-9]')
    $dGood = ($dText -match 'No component store corruption detected|The operation completed successfully')
    $dCodeBad = ($null -ne $dism.Code) -and ([string]$dism.Code -ne '') -and ($dism.Code -ne 0)
    if ($dBad) { Issue 'متوسط' 'فحص مخزن مكونات ويندوز (DISM CheckHealth) لقى مشكلة - محتاج SFC/DISM repair' }
    elseif ($dGood) { }
    elseif ($dCodeBad) { Issue 'متوسط' 'فحص مخزن مكونات ويندوز (DISM CheckHealth) رجع خطأ - محتاج SFC/DISM repair' }
}

# ------------------------------------------------------------ 9  security
Progress 9 16 'Security'
Section '9) الحماية'

$mp = $null
try { $mp = Get-MpComputerStatus -ErrorAction Stop } catch { }
if ($mp) {
    KV 'Defender real-time' $mp.RealTimeProtectionEnabled
    KV 'Defender antivirus' $mp.AntivirusEnabled
    KV 'Signature version' $mp.AntivirusSignatureVersion
    if ($mp.AntivirusSignatureLastUpdated) { KV 'Signatures updated' ($mp.AntivirusSignatureLastUpdated.ToString('yyyy-MM-dd HH:mm')) }
    if ($mp.QuickScanEndTime) { KV 'Last quick scan' ($mp.QuickScanEndTime.ToString('yyyy-MM-dd HH:mm')) }
    if ($mp.FullScanEndTime) { KV 'Last full scan' ($mp.FullScanEndTime.ToString('yyyy-MM-dd HH:mm')) }
    if (-not $mp.RealTimeProtectionEnabled) { Issue 'عالي' 'الحماية الفورية في Defender متوقفة' }
    if (-not $mp.AntivirusEnabled) { Issue 'عالي' 'مضاد الفيروسات (Defender) متوقف' }
    if ($mp.AntivirusSignatureLastUpdated -and $mp.AntivirusSignatureLastUpdated -lt (Get-Date).AddDays(-7)) {
        Issue 'متوسط' 'تعريفات Defender قديمة أكثر من أسبوع'
    }
    if ($mp.FullScanEndTime -and $mp.FullScanEndTime -lt (Get-Date).AddDays(-45)) {
        Issue 'منخفض' ('آخر فحص كامل للفيروسات من ' + [int]((Get-Date) - $mp.FullScanEndTime).TotalDays + ' يوم')
    }
    if (-not $mp.FullScanEndTime) { Issue 'منخفض' 'مفيش فحص كامل للفيروسات مسجل على الجهاز' }
} else {
    KV 'Defender status' 'not available'
}

$threats = @()
try { $threats = @(Get-MpThreatDetection -ErrorAction Stop) } catch { }
if ($threats.Count -gt 0) {
    $recent = $threats | Where-Object { $_.InitialDetectionTime -gt (Get-Date).AddDays(-30) }
    KV 'Threats (30 days)' ((@($recent)).Count)
    foreach ($t in (@($recent) | Select-Object -First 5)) {
        L ('    ' + $t.InitialDetectionTime.ToString('yyyy-MM-dd') + ' | ' + $t.ThreatID + ' | ' + [string]$t.ActionSuccess)
    }
    if ((@($recent)).Count -gt 0) { Issue 'متوسط' ('Defender سجل ' + (@($recent)).Count + ' إصابة/تهديد في آخر 30 يوم') }
}

$avs = Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName AntiVirusProduct
if ($avs) {
    foreach ($a in $avs) { KV 'AV registered' ($a.displayName + ' | state ' + $a.productState) }
}

$fw = Get-NetFirewallProfile -ErrorAction SilentlyContinue
foreach ($f in $fw) {
    KV ('Firewall ' + $f.Name) ('enabled: ' + $f.Enabled)
    if (-not $f.Enabled) { Issue 'عالي' ('جدار الحماية متوقف على بروفايل ' + $f.Name) }
}

$uac = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue
if ($uac) {
    KV 'UAC' ('EnableLUA=' + $uac.EnableLUA + ' | ConsentPrompt=' + $uac.ConsentPromptBehaviorAdmin)
    if ($uac.EnableLUA -eq 0) { Issue 'عالي' 'UAC متوقف - أي برنامج بياخد صلاحيات كاملة من غير سؤال' }
}

$bl = 'not available'
try {
    $blv = Get-BitLockerVolume -ErrorAction Stop
    if ($blv) {
        $bl = (@($blv) | ForEach-Object { [string]$_.MountPoint + '=' + [string]$_.ProtectionStatus }) -join ' , '
    }
} catch {
    $mdb = Run-Native ('manage-bde -status ' + $env:SystemDrive) 5
    if ($mdb.Text) { $bl = (Tail-Lines $mdb.Text 4) }
}
KV 'BitLocker' $bl

try {
    $admins = @(Get-LocalGroupMember -Group 'Administrators' -ErrorAction Stop)
    KV 'Local admins' ((@($admins)).Count)
    foreach ($a in (@($admins) | Select-Object -First 6)) { L ('    - ' + [string]$a.Name + ' (' + [string]$a.ObjectClass + ')') }
    if ((@($admins)).Count -gt 3) { Issue 'منخفض' ('عدد حسابات الأدمن على الجهاز ' + (@($admins)).Count + ' - يفضل يكون أقل') }
} catch { }

$sm = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' -Name SmartScreenEnabled -ErrorAction SilentlyContinue
if ($sm) { KV 'SmartScreen' $sm.SmartScreenEnabled }

# ------------------------------------------------------------ 10  network
Progress 10 16 'Network'
Section '10) الشبكة'

$adapters = Get-NetAdapter -ErrorAction SilentlyContinue
foreach ($a in $adapters) {
    KV ('Adapter ' + $a.Name) ('{0} | {1} | link {2}' -f $a.InterfaceDescription, $a.Status, $a.LinkSpeed)
}
$ips = Get-NetIPConfiguration -ErrorAction SilentlyContinue
foreach ($i in $ips) {
    if ($i.IPv4Address -or $i.IPv6Address) {
        $v4 = (@($i.IPv4Address) | ForEach-Object { [string]$_.IPAddress }) -join ','
        $gw = (@($i.IPv4DefaultGateway) | ForEach-Object { [string]$_.NextHop }) -join ','
        $dns = (@($i.DNSServer | Where-Object { $_.AddressFamily -eq 2 }) | ForEach-Object { [string]$_.ServerAddresses }) -join ','
        KV ('IP ' + $i.InterfaceAlias) ('ip ' + $v4 + ' | gw ' + $gw + ' | dns ' + $dns)
    }
}

$wifi = Run-Native 'netsh wlan show interfaces' 1
if ($wifi.Text -match 'SSID' -or $wifi.Text.Length -gt 40) {
    L ''
    L '  Wi-Fi:'
    foreach ($ln in ($wifi.Text -split "`r?`n")) {
        if ($ln.Trim() -ne '') { L ('    ' + $ln.Trim()) }
    }
}

$prof = Get-NetConnectionProfile -ErrorAction SilentlyContinue
foreach ($p in $prof) { KV 'Connection profile' ($p.Name + ' | ' + $p.NetworkCategory + ' | ' + $p.IPv4Connectivity) }

L ''
L '  Connectivity tests:'
$gwTest = 'n/a'
$gwIp = (@(Get-NetIPConfiguration | ForEach-Object { $_.IPv4DefaultGateway.NextHop }) | Select-Object -First 1)
if ($gwIp) {
    $ok = Test-Connection -ComputerName $gwIp -Count 1 -Quiet -ErrorAction SilentlyContinue
    if ($ok) { $gwTest = 'OK (' + $gwIp + ')' } else { $gwTest = 'FAILED (' + $gwIp + ')' }
}
KV '  Gateway ping' $gwTest
if ($gwTest -like 'FAILED*') { Issue 'عالي' 'مش قادر أوصل للراوتر (ping على الـ gateway فشل)' }

$netOk = Test-Connection -ComputerName '8.8.8.8' -Count 2 -Quiet -ErrorAction SilentlyContinue
KV '  Internet ping' $(if ($netOk) { 'OK' } else { 'FAILED' })
if (-not $netOk) { Issue 'عالي' 'مفيش اتصال إنترنت (ping 8.8.8.8 فشل)' }

$dnsOk = $false
try { $dnsOk = [bool](Resolve-DnsName 'www.microsoft.com' -ErrorAction Stop) } catch { }
KV '  DNS resolve' $(if ($dnsOk) { 'OK' } else { 'FAILED' })
if ($netOk -and -not $dnsOk) { Issue 'عالي' 'الإنترنت شغال بس تحويل الأسماء (DNS) فاشل - غالباً مشكلة DNS' }

$proxy = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
if ($proxy) {
    if ($proxy.ProxyEnable -eq 1) {
        KV 'Proxy' ([string]$proxy.ProxyServer)
        Issue 'منخفض' ('في بروكسي مفعل على الجهاز: ' + [string]$proxy.ProxyServer)
    } else { KV 'Proxy' 'disabled' }
}

$listen = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue
if ($listen) {
    KV 'Listening ports' ((@($listen) | Select-Object -ExpandProperty LocalPort -Unique).Count)
    $procCache = @{}
    $rows = @($listen | Select-Object -ExpandProperty LocalPort -Unique | Sort-Object)
    L '  Open listening ports (port -> process):'
    $shown = 0
    foreach ($pt in $rows) {
        if ($shown -ge 15) { break }
        $c = $listen | Where-Object { $_.LocalPort -eq $pt } | Select-Object -First 1
        $pname = ''
        try {
            $pid2 = $c.OwningProcess
            if ($procCache.ContainsKey([string]$pid2)) { $pname = $procCache[[string]$pid2] }
            else { $pname = (Get-Process -Id $pid2 -ErrorAction Stop).ProcessName; $procCache[[string]$pid2] = $pname }
        } catch { $pname = 'unknown' }
        L ('    {0,5} -> {1}' -f $pt, $pname)
        $shown = $shown + 1
    }
}

$hostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
try {
    $hostsLines = @(Get-Content -LiteralPath $hostsPath -ErrorAction Stop | Where-Object { $_.Trim() -ne '' -and -not $_.Trim().StartsWith('#') })
    KV 'Hosts file entries' $hostsLines.Count
    foreach ($h in ($hostsLines | Select-Object -First 8)) { L ('    ' + $h) }
} catch { }

$w32 = Run-Native 'w32tm /query /status' 1
if ($w32.Text) { KV 'Time sync' (Tail-Lines $w32.Text 3) }

# ------------------------------------------------------------ 11  devices
Progress 11 16 'Devices and drivers'
Section '11) الأجهزة والدرايفرات'

$problems = Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -ne 0 }
KV 'Devices with errors' ((@($problems)).Count)
if ($problems) {
    foreach ($d in (@($problems) | Select-Object -First 20)) {
        L ('    ' + $d.Name + ' | code ' + $d.ConfigManagerErrorCode + ' | ' + $d.DeviceID)
    }
    Issue 'متوسط' ('في ' + (@($problems)).Count + ' جهاز/درايفر عليه خطأ في Device Manager')
}

try {
    $bad = Get-PnpDevice -ErrorAction Stop | Where-Object { $_.Status -eq 'Error' -or $_.Status -eq 'Unknown' }
    foreach ($b in (@($bad) | Select-Object -First 12)) { L ('    PnP: ' + $b.FriendlyName + ' [' + $b.Status + ']') }
} catch { }

$printers = Get-Printer -ErrorAction SilentlyContinue
foreach ($pr in $printers) {
    KV ('Printer ' + $pr.Name) (([string]$pr.PrinterStatus) + ' | offline: ' + $pr.WorkOffline + ' | ' + $pr.DriverName)
}

$drv = Get-CimInstance Win32_PnPSignedDriver
KV 'Signed drivers' ((@($drv)).Count)
$unsigned = @($drv | Where-Object { $_.IsSigned -eq $false -or $_.IsSigned -eq 0 })
KV 'Unsigned drivers' $unsigned.Count
if ($unsigned.Count -gt 0) { Issue 'متوسط' ('في ' + $unsigned.Count + ' درايفر غير موقّع - ممكن يسبب مشاكل أمان/استقرار') }

# ------------------------------------------------------------ 12  power
Progress 12 16 'Power and battery'
Section '12) الطاقة والبطارية'

$scheme = Run-Native 'powercfg /getactivescheme' 1
if ($scheme.Text) { KV 'Power plan' (Tail-Lines $scheme.Text 1) }

$bat = Get-CimInstance Win32_Battery
if ($bat) {
    foreach ($b in $bat) {
        KV 'Battery' ('charge ' + $b.EstimatedChargeRemaining + '% | status ' + $b.BatteryStatus + ' | design ' + $b.DesignVoltage + ' mV')
    }
    $design = $null; $full = $null; $cycles = $null
    try { $design = (Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData -ErrorAction Stop | Select-Object -First 1).DesignedCapacity } catch { }
    try { $full = (Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity -ErrorAction Stop | Select-Object -First 1).FullChargedCapacity } catch { }
    try { $cycles = (Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryCycleCount -ErrorAction Stop | Select-Object -First 1).CycleCount } catch { }
    if ($design) { KV 'Design capacity' ($design.ToString() + ' mWh') }
    if ($full) { KV 'Full charge capacity' ($full.ToString() + ' mWh') }
    if ($design -and $full -and [double]$design -gt 0) {
        $wear = 100.0 * (1.0 - ([double]$full / [double]$design))
        KV 'Battery wear' ('{0:N0}%' -f $wear)
        if ($wear -ge 40) { Issue 'متوسط' ('البطارية فقدت ' + ('{0:N0}' -f $wear) + '% من سعتها الأصلية - قربت تتغير') }
    }
    if ($cycles) { KV 'Cycle count' $cycles }
} else {
    KV 'Battery' 'no battery (desktop)'
}

$sleep = Run-Native 'powercfg /a' 1
if ($sleep.Text) { KV 'Sleep states' (Tail-Lines $sleep.Text 4) }

$wake = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Power-Troubleshooter'; Id = 1; StartTime = $since7 } -MaxEvents 200 -ErrorAction SilentlyContinue
if ($wake) {
    L ''
    L '  Recent wake events:'
    foreach ($w in (@($wake) | Select-Object -First 3)) {
        $m = (($w.Message -replace '\s+', ' ').Trim())
        if ($m.Length -gt 160) { $m = $m.Substring(0, 160) + '...' }
        L ('    ' + $w.TimeCreated.ToString('MM-dd HH:mm') + ' | ' + $m)
    }
}

# ------------------------------------------------------------ 13  performance
Progress 13 16 'Performance snapshot'
Section '13) الأداء اللحظي'

$cpuNow = $null
try { $cpuNow = (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average } catch { }
if ($null -eq $cpuNow) { KV 'CPU load' 'n/a' } else { KV 'CPU load' (([string]$cpuNow) + '%') }
if ($cpuNow -and [double]$cpuNow -ge 85) { Issue 'متوسط' ('حمل المعالج عالي دلوقتي (' + $cpuNow + '%)') }

$topMem = Get-Process -ErrorAction SilentlyContinue | Sort-Object -Property WorkingSet64 -Descending | Select-Object -First 10
L ''
L '  Top 10 by memory:'
foreach ($p in $topMem) {
    L ('    {0,-28} {1,8:N0} MB' -f $p.ProcessName, ($p.WorkingSet64 / 1MB))
}
$topCpu = Get-Process -ErrorAction SilentlyContinue | Sort-Object -Property CPU -Descending | Select-Object -First 5
L ''
L '  Top 5 by CPU time:'
foreach ($p in $topCpu) {
    $cpuSec = 0
    if ($p.CPU) { $cpuSec = [double]$p.CPU }
    L ('    {0,-28} {1,10:N0} s' -f $p.ProcessName, $cpuSec)
}
$procs = Get-Process -ErrorAction SilentlyContinue
KV 'Processes' ((@($procs)).Count)

# ------------------------------------------------------------ 14  tasks
Progress 14 16 'Scheduled tasks'
Section '14) المهام المجدولة الفاشلة'

$failedTasks = New-Object System.Collections.ArrayList
$sw = [Diagnostics.Stopwatch]::StartNew()
$tasks = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' }
$checked = 0
if ($tasks) {
    foreach ($t in $tasks) {
        if ($sw.Elapsed.TotalSeconds -gt 40) { break }
        $checked = $checked + 1
        try {
            $info = $t | Get-ScheduledTaskInfo -ErrorAction Stop
            if ($info -and $info.LastTaskResult -ne 0 -and $info.LastTaskResult -ne 267009 -and $info.LastTaskResult -ne 267011 -and $info.LastTaskResult -ne 267014) {
                if ($info.LastRunTime -and $info.LastRunTime -gt (Get-Date).AddDays(-14)) {
                    [void]$failedTasks.Add(@{ Name = [string]$t.TaskName; Path = [string]$t.TaskPath; Result = [long]$info.LastTaskResult; Last = $info.LastRunTime })
                }
            }
        } catch { }
    }
}
KV 'Tasks checked' $checked
KV 'Failing tasks (14 days)' ($failedTasks.Count)
if ($failedTasks.Count -gt 0) {
    foreach ($f in ($failedTasks | Select-Object -First 10)) {
        L ('    ' + $f.Name + ' | ' + $f.Path + ' | result ' + $f.Result + ' (0x' + ('{0:X}' -f $f.Result) + ') | ' + $f.Last.ToString('yyyy-MM-dd HH:mm'))
    }
    Issue 'منخفض' ('في ' + $failedTasks.Count + ' مهمة مجدولة بتفشل')
}

# ------------------------------------------------------------ 15  apps
Progress 15 16 'Installed programs'
Section '15) البرامج المثبتة'

$unKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
$apps = @()
foreach ($uk in $unKeys) {
    $apps += @(Get-ItemProperty -Path $uk -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName })
}
$apps = $apps | Sort-Object -Property DisplayName -Unique
KV 'Installed programs' ((@($apps)).Count)
L ''
L '  30 most recently installed:'
$sorted = $apps | Sort-Object -Property @{ Expression = { if ($_.InstallDate) { [string]$_.InstallDate } else { '00000000' } }; Descending = $true }
foreach ($a in ($sorted | Select-Object -First 30)) {
    $idate = [string]$a.InstallDate
    if ($idate.Length -eq 8) { $idate = $idate.Substring(0, 4) + '-' + $idate.Substring(4, 2) + '-' + $idate.Substring(6, 2) }
    if (-not $idate) { $idate = '-' }
    L ('    ' + $idate + ' | ' + $a.DisplayName + ' | ' + [string]$a.DisplayVersion)
}

# ------------------------------------------------------------ 16  cleanup
Progress 16 16 'Temp files and cleanup'
Section '16) ملفات مؤقتة ومساحة قابلة للتحرير'

function Get-DirSizeMB([string]$path) {
    try {
        if (-not (Test-Path -LiteralPath $path)) { return -1 }
        $sum = (Get-ChildItem -LiteralPath $path -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $sum) { return 0 }
        return [math]::Round([double]$sum / 1MB, 1)
    } catch { return -1 }
}

$tmpUser = Get-DirSizeMB $env:TEMP
KV 'User temp' (MBText $tmpUser)
if ($tmpUser -gt 3000) { Issue 'منخفض' ('مجلد Temp فيه ' + ('{0:N1}' -f $tmpUser) + ' MB - ينفع يتنضف') }

$tmpWin = -1
if ($env:SystemRoot) { $tmpWin = Get-DirSizeMB (Join-Path $env:SystemRoot 'Temp') }
KV 'Windows temp' (MBText $tmpWin)

$sd = -1
if ($env:SystemRoot) { $sd = Get-DirSizeMB (Join-Path $env:SystemRoot 'SoftwareDistribution\Download') }
KV 'Update download cache' (MBText $sd)

$rb = Get-DirSizeMB ((Get-PSDrive -Name ($env:SystemDrive -replace ':','') -ErrorAction SilentlyContinue).Root + '$Recycle.Bin')
KV 'Recycle bin' (MBText $rb)

$old = ''
if ($env:SystemDrive) { $old = Join-Path $env:SystemDrive '\Windows.old' }
if ($old -and (Test-Path -LiteralPath $old)) { KV 'Windows.old' ('present - ' + (MBText (Get-DirSizeMB $old))) } else { KV 'Windows.old' 'none' }

foreach ($bf in @('pagefile.sys', 'hiberfil.sys', 'swapfile.sys')) {
    $fp = Join-Path ($env:SystemDrive + '\') $bf
    if (Test-Path -LiteralPath $fp) {
        try { KV $bf ('{0:N0} MB' -f ((Get-Item -LiteralPath $fp -Force).Length / 1MB)) } catch { }
    }
}

# =====================================================================
#  Build the report
# =====================================================================

function Compose-Report {
    $out = New-Object System.Collections.Generic.List[string]
    $sep = ('=' * 78)
    $dash = ('-' * 78)

    $out.Add($sep)
    $out.Add('        فحص شامل لنظام ويندوز  -  تقرير')
    $out.Add($sep)
    $out.Add(('  Report version : ' + $ScriptVer))
    $out.Add(('  Generated      : ' + $StartTime.ToString('yyyy-MM-dd HH:mm:ss')))
    $out.Add(('  Computer       : ' + $env:COMPUTERNAME))
    $out.Add(('  User           : ' + $env:USERNAME))
    $out.Add(('  Run as admin   : ' + $IsAdmin))
    if ($DeepRan) { $out.Add('  Mode           : Full scan (SFC + DISM)') } else { $out.Add('  Mode           : Quick scan (deep file check not run)') }
    $out.Add(('  Scan duration  : ' + ((Get-Date) - $StartTime).ToString('hh\:mm\:ss')))
    $out.Add($dash)

    # verdict
    $high = @($Issues | Where-Object { $_.Sev -eq 'عالي' }).Count
    $med  = @($Issues | Where-Object { $_.Sev -eq 'متوسط' }).Count
    $low  = @($Issues | Where-Object { $_.Sev -eq 'منخفض' }).Count
    $verdict = 'سليمة'
    if ($high -gt 0) { $verdict = 'فيها مشاكل مهمة' }
    elseif ($med -gt 0) { $verdict = 'تحتاج متابعة' }
    elseif ($low -gt 0) { $verdict = 'سليمة مع ملاحظات بسيطة' }

    $out.Add(('  الحالة العامة : ' + $verdict + '    (عالي ' + $high + ' / متوسط ' + $med + ' / منخفض ' + $low + ')'))
    $out.Add($dash)
    $out.Add('  أهم النتائج (اقرا ده الأول):')
    if ($Issues.Count -eq 0) {
        $out.Add('    مفيش أي مشكلة ظاهرة في الفحص. كل حاجة طبيعية.')
    } else {
        foreach ($sev in @('عالي', 'متوسط', 'منخفض')) {
            foreach ($i in ($Issues | Where-Object { $_.Sev -eq $sev })) {
                $out.Add(('    [' + $i.Sev + ']  ' + $i.Text))
            }
        }
    }
    $out.Add($sep)
    $out.Add('')

    foreach ($s in $Sections) {
        $out.Add($sep)
        $out.Add('  ' + $s.Title)
        $out.Add($sep)
        foreach ($ln in $s.Lines) { $out.Add([string]$ln) }
        $out.Add('')
    }

    $out.Add($sep)
    $out.Add('  إزاي تبعت التقرير')
    $out.Add($sep)
    $out.Add('  1. الملف اللي هتبعته هو: ' + $ReportPath)
    $out.Add('  2. ابعته على واتساب كـ Document (مش صورة) - نص عادي وفيه كل حاجة.')
    $out.Add('  3. ابعته زي ما هو، من غير ما تعدل فيه.')
    $out.Add('  4. لو الجهاز فيه أكتر من مشكلة، اقرا قسم "أهم النتائج" اللي فوق.')
    $out.Add($sep)
    return $out
}

function Save-Report {
    try {
        $lines = @(Compose-Report)
        $text = ($lines -join "`r`n") + "`r`n"
        $enc = New-Object System.Text.UTF8Encoding($true)
        [IO.File]::WriteAllText($ReportPath, $text, $enc)
        return $true
    } catch {
        Write-Host ('  [warn] could not write the report: ' + $_.Exception.Message)
        return $false
    }
}

Write-Host ''
Write-Host '  Writing the report ...'
$ok = Save-Report

# ---------------------------------------------------------------------
#  Optional deep check
# ---------------------------------------------------------------------
$answer = Read-YesNo 'Run the deep file check now (SFC + DISM scan)? Takes 10-20 minutes. [Y/N] (auto-N in 20s)' 20 'N'
if ($answer -eq 'Y') {
    Write-Host ''
    Write-Host '  Deep check started. Do not close this window.'
    $DeepRan = $true
    Section '17) فحص ملفات النظام (SFC + DISM) - الفحص العميق'

    Write-Host '    [1/2] sfc /verifyonly  (this is the slow one)'
    $sfc = Run-Native 'sfc /verifyonly' 45
    KV 'SFC exit code' $sfc.Code
    if ($sfc.Code -eq 0) {
        KV 'SFC result' 'no integrity violations found'
    } elseif (($null -eq $sfc.Code) -or ([string]$sfc.Code -eq '')) {
        if ([string]$sfc.Text -match 'did not find any integrity violations') { KV 'SFC result' 'no integrity violations found' }
        elseif ([string]$sfc.Text -match 'unable to fix|found corrupt files') { KV 'SFC result' 'problems found'; Issue 'عالي' 'فحص SFC لقى مشاكل في ملفات النظام - محتاج إصلاح' }
        else { KV 'SFC result' 'exit code not available - read the output below' }
    } elseif ($sfc.Code -eq -1) {
        KV 'SFC result' 'timeout - did not finish in 45 minutes'
        Issue 'متوسط' 'فحص SFC مجاش بنتيجة (timeout) - ينفع يتعاد لوحده'
    } elseif ($sfc.Code -lt 0) {
        KV 'SFC result' 'could not start'
        Issue 'منخفض' 'فحص SFC معرفش يشتغل - مش مشكلة في النظام نفسه'
    } else {
        KV 'SFC result' 'problems found or could not run'
        Issue 'عالي' ('فحص SFC لقى مشاكل في ملفات النظام (exit ' + $sfc.Code + ') - محتاج إصلاح')
    }
    $sfcTail = $sfc.Text
    if ($sfcTail) {
        L ''
        L '  SFC output (last lines):'
        $sfcLines = $sfcTail -split "`r?`n" | Where-Object { $_.Trim() -ne '' }
        foreach ($ln in ($sfcLines | Select-Object -Last 15)) { L ('    ' + $ln.Trim()) }
    }

    Write-Host '    [2/2] DISM /Online /Cleanup-Image /ScanHealth'
    $dism = Run-Native 'DISM /Online /Cleanup-Image /ScanHealth' 40
    KV 'DISM exit code' $dism.Code
    $sText = [string]$dism.Text
    if ($dism.Code -eq 0) { KV 'DISM result' 'component store is healthy' }
    elseif (($null -eq $dism.Code) -or ([string]$dism.Code -eq '')) {
        if ($sText -match 'is repairable|is not repairable|corruption was detected') { KV 'DISM result' 'repairable corruption'; Issue 'عالي' 'DISM لقى مشاكل في مخزن المكونات - محتاج /RestoreHealth' }
        elseif ($sText -match 'No component store corruption detected|The operation completed successfully') { KV 'DISM result' 'component store is healthy' }
        else { KV 'DISM result' 'exit code not available - read the output below' }
    }
    elseif ($dism.Code -eq -1) { KV 'DISM result' 'timeout' }
    elseif ($dism.Code -lt 0) { KV 'DISM result' 'could not start'; Issue 'منخفض' 'فحص DISM معرفش يشتغل' }
    else {
        KV 'DISM result' 'repairable corruption or error'
        Issue 'عالي' ('DISM لقى مشاكل في مخزن المكونات (exit ' + $dism.Code + ') - محتاج /RestoreHealth')
    }
    if ($dism.Text) {
        L ''
        L '  DISM output (last lines):'
        $dLines = $dism.Text -split "`r?`n" | Where-Object { $_.Trim() -ne '' }
        foreach ($ln in ($dLines | Select-Object -Last 15)) { L ('    ' + $ln.Trim()) }
    }

    Write-Host '    rewriting the report ...'
    $ok = Save-Report
}

# ---------------------------------------------------------------------
Write-Host ''
Write-Host '  ============================================'
if ($ok) {
    Write-Host '   DONE. Report saved.'
    Write-Host ''
    Write-Host ('   ' + $ReportPath)
    Write-Host ''
    Write-Host '   Send this .txt file on WhatsApp as a Document.'
} else {
    Write-Host '   ERROR: could not write the report file.'
    Write-Host ('   Tried: ' + $ReportPath)
}
Write-Host '  ============================================'
Write-Host ''

if ($ok) {
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $ReportPath + '"') } catch { }
}

Write-Host '  Press any key to close this window.'
try { $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown') } catch { Start-Sleep -Seconds 60 }

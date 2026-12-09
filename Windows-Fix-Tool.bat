@echo off
setlocal EnableExtensions
title Windows Fix Tool
chcp 65001 >nul 2>&1
color 07
cls
echo.
echo  ==========================================================
echo    Windows Fix Tool  -  v1.0
echo    Asks you BEFORE every change. Nothing is deleted
echo    unless you say yes. A restore point comes first.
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
  echo  Administrator rights are needed.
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
set "PSFILE=%TEMP%\WinFixScript.ps1"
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
echo  Could not prepare the tool. Make sure PowerShell is available
echo  and that this file was not modified.
echo.
pause
exit /b 2

:runfail
echo.
echo  The tool stopped with an error (code %RC%).
echo  If a report file was created, it is on your Desktop.
echo.
pause
exit /b 3

@@PS_BODY@@
# =====================================================================
#  Windows Fix Tool - asks before every change, deletes nothing unless
#  the user says yes, restore point first.
# =====================================================================
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference    = 'SilentlyContinue'
$ConfirmPreference     = 'None'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$ToolVer   = '1.0'
$StartTime = Get-Date
$Stamp     = Get-Date -Format 'yyyyMMdd-HHmm'
$IsAdmin   = $false
try { $IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { }
if (-not $IsAdmin) {
    Write-Host ''
    Write-Host '  This tool must run as Administrator. Close it, right-click the file,'
    Write-Host '  choose "Run as administrator", and try again.'
    Read-Host '  Press Enter to close' | Out-Null
    exit 1
}

$Actions = New-Object System.Collections.ArrayList
function Act([string]$status, [string]$text) { [void]$Actions.Add(@{ S = $status; T = $text }) }
$Notes = New-Object System.Collections.ArrayList
function Note([string]$text) { [void]$Notes.Add($text) }

function Head([string]$n, [string]$title) {
    Write-Host ''
    Write-Host '  ----------------------------------------------------------'
    Write-Host ('   STEP ' + $n + ': ' + $title) -ForegroundColor Cyan
    Write-Host '  ----------------------------------------------------------'
}
function Say([string]$t) { Write-Host ('  ' + $t) }
function Warn([string]$t) { Write-Host ('  ' + $t) -ForegroundColor Yellow }
function Good([string]$t) { Write-Host ('  ' + $t) -ForegroundColor Green }
function Ask([string]$q) {
    while ($true) {
        $a = Read-Host ('  ' + $q + ' [Y/N, Enter = No]')
        if ($null -eq $a) { return $false }
        $a = $a.Trim().ToUpper()
        if ($a -eq '') { return $false }
        if ($a -eq 'Y' -or $a -eq 'YES') { return $true }
        if ($a -eq 'N' -or $a -eq 'NO') { return $false }
    }
}
function Fmt([double]$b) {
    if ($b -ge 1GB) { return ('{0:N2} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N0} MB' -f ($b / 1MB)) }
    return ('{0:N0} KB' -f ($b / 1KB))
}
function Get-FreeBytes([string]$letter) {
    try { return [int64](New-Object System.IO.DriveInfo($letter)).AvailableFreeSpace } catch { return [int64]-1 }
}
function Get-DirSize([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return [int64]0 }
    $m = Get-ChildItem -LiteralPath $p -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
    if ($m.Sum) { return [int64]$m.Sum }
    return [int64]0
}
function Test-PendingReboot {
    $r = New-Object System.Collections.ArrayList
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { [void]$r.Add('Component servicing (CBS) is waiting for restart') }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { [void]$r.Add('Windows Update is waiting for restart') }
    return ,$r
}

# ---------- output location ----------
function Get-OutDir {
    $c = New-Object System.Collections.ArrayList
    try { $d = [Environment]::GetFolderPath('Desktop'); if ($d) { [void]$c.Add($d) } } catch { }
    [void]$c.Add((Join-Path $env:USERPROFILE 'Desktop'))
    [void]$c.Add((Join-Path $env:USERPROFILE 'Documents'))
    [void]$c.Add($env:TEMP)
    foreach ($x in $c) { if ($x -and (Test-Path -LiteralPath $x)) { return $x } }
    return $env:TEMP
}
$OutDir     = Get-OutDir
$ReportPath = Join-Path $OutDir ('WinFix-Report-' + $Stamp + '.txt')
$SysLetter  = $env:SystemDrive.TrimEnd(':')

$StateDir  = Join-Path $env:ProgramData 'TITAN-WinFix'
$StateFile = Join-Path $StateDir 'state.txt'
function Get-State([string]$k) {
    try {
        if (Test-Path -LiteralPath $StateFile) {
            foreach ($ln in (Get-Content -LiteralPath $StateFile)) { if ($ln -like ($k + '=*')) { return $ln.Substring($k.Length + 1) } }
        }
    } catch { }
    return $null
}
function Set-State([string]$k, [string]$v) {
    try {
        if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
        $keep = @()
        if (Test-Path -LiteralPath $StateFile) { $keep = @(Get-Content -LiteralPath $StateFile | Where-Object { $_ -notlike ($k + '=*') }) }
        if ($null -ne $v) { $keep += ($k + '=' + $v) }
        Set-Content -LiteralPath $StateFile -Value $keep -Encoding ASCII
    } catch { }
}

# ---------------------------------------------------------------------
#  Intro + system snapshot
# ---------------------------------------------------------------------
Write-Host ''
Write-Host '  Windows Fix Tool' -ForegroundColor Cyan
Write-Host '  - It asks before every change. Press Enter = No.'
Write-Host '  - Nothing is deleted unless you say Y to that exact item.'
Write-Host '  - Your personal files are never touched.'
Write-Host '  - Startup programs are only turned off (can be turned on again).'

$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$OsName  = [string]$os.Caption
$OsBuild = [string]$os.BuildNumber
$Model   = ([string]$cs.Manufacturer + ' ' + [string]$cs.Model)
$FreeC0  = Get-FreeBytes $SysLetter
$FreeD0  = Get-FreeBytes 'D'
Write-Host ''
Say ('PC      : ' + $Model)
Say ('Windows : ' + $OsName + ' (build ' + $OsBuild + ')')
Say ('Free on ' + $SysLetter + ': ' + (Fmt $FreeC0))
if ($FreeD0 -ge 0) { Say ('Free on D: ' + (Fmt $FreeD0)) }

$pend = Test-PendingReboot
$RebootPending = ($pend.Count -gt 0)
$ti = Get-Service -Name TrustedInstaller
$tiw = Get-Process -Name TiWorker -ErrorAction SilentlyContinue
if ($ti) { Say ('TrustedInstaller service: ' + $ti.Status) }
if ($tiw) { Say 'Windows Update worker (TiWorker) is running right now.' }
if ($RebootPending) {
    Write-Host ''
    Warn 'WINDOWS NEEDS A RESTART (updates are waiting):'
    foreach ($p in $pend) { Warn ('   - ' + $p) }
    Warn 'That is why the update service looks stuck. Restart fixes it.'
    Warn 'This tool will do the safe steps now, and skip the ones that need'
    Warn 'a clean restart (update-cache cleanup and DISM/SFC).'
    Act 'معلومة' 'ويندوز مستني Restart عشان يكمّل التحديثات (وده سبب إن TrustedInstaller واقفة).'
} else {
    Good 'No restart is waiting.'
}
if ((Get-State 'DismSfcPending') -eq '1') {
    Write-Host ''
    if (-not $RebootPending) { Good 'Welcome back. DISM/SFC was waiting for you after the restart. It is offered in the last step.' }
}

$ProceedChanges = $true

# ---------------------------------------------------------------------
#  STEP 1 - Restore point
# ---------------------------------------------------------------------
function Step-Restore {
    Head '1' 'System Restore point (your undo button)'
    $sysDrv = $env:SystemDrive + '\'
    $recent = $null
    try {
        $recent = Get-ComputerRestorePoint -ErrorAction Stop |
            Where-Object { $_.Description -like 'TITAN WinFix*' } |
            Where-Object { [Management.ManagementDateTimeConverter]::ToDateTime($_.CreationTime) -gt (Get-Date).AddDays(-2) } |
            Select-Object -First 1
    } catch { }
    if ($recent) {
        Good 'A restore point from this tool already exists (last 2 days). Good.'
        Act 'تم' 'كان فيه نقطة استعادة من الأداة دي بالفعل (آخر يومين)، فاستخدمتها ومعملتش واحدة جديدة.'
        return $true
    }
    Say 'There is no restore point on this PC yet.'
    Say 'This step turns on System Protection for drive C: (uses up to 3 GB)'
    Say 'and creates a restore point named "TITAN WinFix". Nothing is deleted.'
    $pol = $null
    try { $pol = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore' -Name DisableSR -ErrorAction Stop).DisableSR } catch { }
    if ($pol -eq 1) { Warn 'Note: a policy on this PC says System Restore is disabled. It may refuse.' }
    if (Ask 'Turn on System Protection and create a restore point?') {
        $ok = $false
        $srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
        $old = $null
        try { $old = (Get-ItemProperty -LiteralPath $srKey -Name SystemRestorePointCreationFrequency -ErrorAction Stop).SystemRestorePointCreationFrequency } catch { }
        try {
            Enable-ComputerRestore -Drive $sysDrv -ErrorAction Stop
            Say 'System Protection is on.'
        } catch { Warn ('Could not turn on System Protection: ' + $_.Exception.Message) }
        try { cmd.exe /c ('vssadmin resize shadowstorage /for=' + $SysLetter + ': /on=' + $SysLetter + ': /maxsize=3GB') | Out-Null } catch { }
        try { Set-ItemProperty -LiteralPath $srKey -Name SystemRestorePointCreationFrequency -Value 0 -Type DWord -ErrorAction Stop } catch { }
        Say 'Creating the restore point (can take a minute) ...'
        try {
            Checkpoint-Computer -Description 'TITAN WinFix before changes' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        } catch { Warn ('Restore point error: ' + $_.Exception.Message) }
        try {
            if ($null -ne $old) { Set-ItemProperty -LiteralPath $srKey -Name SystemRestorePointCreationFrequency -Value $old -Type DWord }
            else { Remove-ItemProperty -LiteralPath $srKey -Name SystemRestorePointCreationFrequency -ErrorAction SilentlyContinue }
        } catch { }
        try {
            $chk = Get-ComputerRestorePoint -ErrorAction Stop | Where-Object { $_.Description -like 'TITAN WinFix*' } | Select-Object -Last 1
            if ($chk) { $ok = $true }
        } catch { }
        if ($ok) {
            Good 'Restore point created and verified.'
            Say 'To go back later: press Win+R, type  rstrui  and pick "TITAN WinFix before changes".'
            Act 'تم' 'شغّلت حماية النظام على C وعملت نقطة استعادة اسمها "TITAN WinFix before changes" (اتأكدت إنها اتسجلت).'
            return $true
        }
        Warn 'The restore point could not be verified.'
        Act 'فشل' 'معرفتش أعمل نقطة استعادة أو أتأكد إنها اتسجلت.'
    } else {
        Act 'اتخطى' 'رفضت إنك تشغّل حماية النظام وتعمل نقطة استعادة.'
    }
    if (Ask 'Continue the other steps WITHOUT a restore point?') {
        Note 'كملت الخطوات من غير نقطة استعادة بقرار منك.'
        return $true
    }
    Warn 'OK. No changes will be made. (The report will still be written.)'
    Act 'اتخطى' 'وقفت كل خطوات التغيير لأنه مفيش نقطة استعادة ومرضيتش تكمّل من غيرها.'
    return $false
}
$ProceedChanges = Step-Restore

# ---------------------------------------------------------------------
#  STEP 2 - Optional cleanup (asks, lists exactly what goes)
# ---------------------------------------------------------------------
function Get-CleanInfo([string]$label, [string]$path) {
    $files = @(Get-ChildItem -LiteralPath $path -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'WinFixScript.ps1' })
    $sum = 0
    foreach ($f in $files) { $sum += $f.Length }
    $top = @($files | Sort-Object Length -Descending | Select-Object -First 5)
    return @{ Label = $label; Path = $path; Count = $files.Count; Bytes = [int64]$sum; Top = $top }
}
function Show-CleanInfo($i) {
    Write-Host ''
    Say ($i.Label)
    Say ('   Folder : ' + $i.Path)
    Say ('   Files  : ' + $i.Count + '   Size: ' + (Fmt $i.Bytes))
    if ($i.Top.Count -gt 0) {
        Say '   Biggest files that would go:'
        foreach ($t in $i.Top) { Say ('     - ' + $t.Name + '  (' + (Fmt $t.Length) + ')') }
    }
}
function Clear-FolderContents([string]$path) {
    $before = Get-DirSize $path
    Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'WinFixScript.ps1' } | ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
    $after = Get-DirSize $path
    return [int64]($before - $after)
}
function Get-RecycleInfo {
    $n = 0; $sum = [int64]0; $names = New-Object System.Collections.ArrayList
    try {
        $sh = New-Object -ComObject Shell.Application
        $bin = $sh.NameSpace(10)
        foreach ($it in $bin.Items()) { $n++; $sum += [int64]$it.Size; if ($names.Count -lt 5) { [void]$names.Add([string]$it.Name) } }
    } catch { }
    return @{ Count = $n; Bytes = $sum; Names = $names }
}

function Step-Cleanup {
    Head '2' 'Optional cleanup of temporary files'
    Say 'This step is optional. Below is the exact list of what could be removed.'
    Say 'Nothing is removed unless you say Y for that item. If you say N, the'
    Say 'tool simply moves on. Your documents, pictures, videos are never in it.'
    $before = Get-FreeBytes $SysLetter
    Write-Host ''
    Say 'Measuring ... (a minute)'
    $uTemp = Get-CleanInfo 'A) Your temporary files (apps leave these behind)' $env:TEMP
    $wTemp = Get-CleanInfo 'B) Windows temporary files' (Join-Path $env:SystemRoot 'Temp')
    $updPath = Join-Path $env:SystemRoot 'SoftwareDistribution\Download'
    $upd = $null
    if (-not $RebootPending) { $upd = Get-CleanInfo 'C) Windows Update download cache (re-downloads if needed)' $updPath }
    $rb = Get-RecycleInfo

    Show-CleanInfo $uTemp
    Show-CleanInfo $wTemp
    if ($upd) { Show-CleanInfo $upd }
    else {
        Write-Host ''
        Say 'C) Windows Update download cache: SKIPPED for now.'
        Say '   Updates are waiting for a restart, so this cache must stay until after it.'
        Say '   Run this tool again after the restart to clean it.'
        Act 'اتخطى' 'كاش تحديثات ويندوز: اتخطيته عشان فيه تحديثات مستنية Restart. شغّل الملف تاني بعد الـ Restart.'
    }
    Write-Host ''
    Say 'D) Recycle Bin (files you already deleted - this empties it for good)'
    Say ('   Items  : ' + $rb.Count + '   Size: ' + (Fmt $rb.Bytes))
    foreach ($nm in $rb.Names) { Say ('     - ' + $nm) }
    Write-Host ''
    Say 'Tip: open the Recycle Bin first and check it before you say Y to D.'

    $doneAny = $false

    Write-Host ''
    if ($uTemp.Count -gt 0) {
        if (Ask ('Remove list A (' + (Fmt $uTemp.Bytes) + ')? Files in use are skipped.')) {
            $f = Clear-FolderContents $env:TEMP; $doneAny = $true
            Good ('   Done, freed ' + (Fmt $f))
            Act 'تم' ('مسحت الملفات المؤقتة للمستخدم (Temp)، اتحرر ' + (Fmt $f) + '. الملفات المفتوحة اتسابت.')
        } else { Act 'اتخطى' 'الملفات المؤقتة للمستخدم: رفضت المسح، متلمستش.' }
    } else { Say 'List A is empty, nothing to do.' }

    if ($wTemp.Count -gt 0) {
        if (Ask ('Remove list B (' + (Fmt $wTemp.Bytes) + ')? Files in use are skipped.')) {
            $f = Clear-FolderContents (Join-Path $env:SystemRoot 'Temp'); $doneAny = $true
            Good ('   Done, freed ' + (Fmt $f))
            Act 'تم' ('مسحت الملفات المؤقتة بتاعة ويندوز (Windows\Temp)، اتحرر ' + (Fmt $f) + '.')
        } else { Act 'اتخطى' 'الملفات المؤقتة بتاعة ويندوز: رفضت المسح، متلمستش.' }
    } else { Say 'List B is empty, nothing to do.' }

    if ($upd) {
        if ($upd.Count -gt 0) {
            if (Ask ('Remove list C (' + (Fmt $upd.Bytes) + ')? Update service is paused for a moment, then restored.')) {
                $svcs = @()
                foreach ($sn in @('wuauserv', 'bits')) {
                    $s = Get-Service -Name $sn -ErrorAction SilentlyContinue
                    if ($s -and $s.Status -eq 'Running') { $svcs += $sn }
                }
                foreach ($sn in $svcs) { Stop-Service -Name $sn -Force -ErrorAction SilentlyContinue }
                Start-Sleep -Seconds 2
                $f = Clear-FolderContents $updPath; $doneAny = $true
                foreach ($sn in $svcs) { Start-Service -Name $sn -ErrorAction SilentlyContinue }
                Good ('   Done, freed ' + (Fmt $f))
                Act 'تم' ('مسحت كاش تحديثات ويندوز (SoftwareDistribution\Download)، اتحرر ' + (Fmt $f) + '. وقفت خدمة التحديث لحظة وشغّلتها تاني.')
            } else { Act 'اتخطى' 'كاش تحديثات ويندوز: رفضت المسح، متلمستش.' }
        } else { Say 'List C is empty, nothing to do.' }
    }

    if ($rb.Count -gt 0) {
        if (Ask ('Empty the Recycle Bin (' + (Fmt $rb.Bytes) + ')? This cannot be undone.')) {
            try {
                Clear-RecycleBin -Force -ErrorAction Stop
                Good '   Recycle Bin emptied.'; $doneAny = $true
                Act 'تم' ('فضّيت سلة المحذوفات (' + (Fmt $rb.Bytes) + ').')
            } catch { Warn '   Could not empty it.'; Act 'فشل' 'معرفتش أفضّي سلة المحذوفات.' }
        } else { Act 'اتخطى' 'سلة المحذوفات: رفضت تفضيها، متلمستش.' }
    } else { Say 'Recycle Bin is already empty.' }

    $after = Get-FreeBytes $SysLetter
    if ($doneAny) {
        Write-Host ''
        Good ('Free space on ' + $SysLetter + ': ' + (Fmt $before) + '  ->  ' + (Fmt $after))
    }
}
if ($ProceedChanges) {
    if (Ask 'Do you want to look at the cleanup options now?') { Step-Cleanup }
    else { Act 'اتخطى' 'خطوة تنضيف الملفات المؤقتة: اخترت تتخطاها بالكامل، مفيش حاجة اتمسحت.' }
}

# ---------------------------------------------------------------------
#  STEP 3 - Suggest moving big files from C to D (move, never delete)
# ---------------------------------------------------------------------
function Step-Move {
    Head '3' 'Free C: by moving big files to D: (move, not delete)'
    $dv = $null
    try { $dv = Get-Volume -DriveLetter D -ErrorAction Stop } catch { }
    if (-not $dv -or [string]$dv.DriveType -ne 'Fixed') {
        Say 'No fixed D: drive found. Skipping this step.'
        Act 'اتخطى' 'نقل ملفات لـ D: مفيش درايف D ثابت.'
        return
    }
    Say ('D: has ' + (Fmt $dv.SizeRemaining) + ' free.')
    $folders = New-Object System.Collections.ArrayList
    foreach ($n in @('Desktop', 'MyDocuments', 'MyPictures', 'MyVideos', 'MyMusic')) {
        try { $p = [Environment]::GetFolderPath($n); if ($p) { [void]$folders.Add($p) } } catch { }
    }
    [void]$folders.Add((Join-Path $env:USERPROFILE 'Downloads'))
    $folders = @($folders | Select-Object -Unique | Where-Object { (Test-Path -LiteralPath $_) -and ($_ -like ($env:SystemDrive + '\*')) })
    Write-Host ''
    Say 'Sizes of your folders on C: (for information only):'
    foreach ($f in $folders) { Say ('   ' + (Split-Path $f -Leaf).PadRight(12) + (Fmt (Get-DirSize $f))) }
    Write-Host ''
    Say 'Looking for big files (300 MB or more) in those folders ...'
    $big = @()
    foreach ($f in $folders) {
        $big += @(Get-ChildItem -LiteralPath $f -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object {
            $_.Length -ge 300MB -and (([int]$_.Attributes -band 0x400) -eq 0) -and (([int]$_.Attributes -band 0x1000) -eq 0) -and (([int]$_.Attributes -band 0x400000) -eq 0)
        })
    }
    $big = @($big | Sort-Object Length -Descending | Select-Object -First 15)
    if ($big.Count -eq 0) {
        Say 'No big files found there.'
        Act 'معلومة' 'مفيش ملفات كبيرة (أكتر من 300 ميجا) في مجلداتك على C عشان تتنقل.'
    } else {
        $i = 0
        foreach ($b in $big) { $i++; Say ('  ' + $i.ToString().PadLeft(2) + ')  ' + (Fmt $b.Length).PadLeft(9) + '   ' + $b.FullName) }
        Write-Host ''
        Say 'Type the numbers you want MOVED to D:\Moved-From-C (example: 1 3),'
        Say 'or press Enter to move nothing. Files are moved, never deleted, and'
        Say 'an Undo-Move.bat file is written so you can put them back.'
        $in = Read-Host '  Numbers'
        $sel = @()
        if ($in) {
            foreach ($tok in ($in -split '[,\s]+')) { if ($tok -match '^\d+$') { $n = [int]$tok; if ($n -ge 1 -and $n -le $big.Count -and ($sel -notcontains $n)) { $sel += $n } } }
        }
        if ($sel.Count -eq 0) {
            Act 'اتخطى' 'نقل الملفات الكبيرة لـ D: مخترتش حاجة.'
        } else {
            $total = [int64]0
            foreach ($n in $sel) { $total += $big[$n - 1].Length }
            Say ('You chose ' + $sel.Count + ' file(s), ' + (Fmt $total) + ' in total.')
            if ($total -gt ($dv.SizeRemaining - 5GB)) {
                Warn 'Not enough free room on D: for that. Nothing moved.'
                Act 'اتخطى' 'نقل الملفات: المساحة على D مش كفاية.'
            } elseif (Ask 'Move them now?') {
                $destRoot = 'D:\Moved-From-C'
                try { New-Item -ItemType Directory -Path $destRoot -Force -ErrorAction Stop | Out-Null } catch { }
                $undo = New-Object System.Collections.ArrayList
                [void]$undo.Add('@echo off')
                [void]$undo.Add('chcp 65001 >nul')
                [void]$undo.Add('rem Puts the moved files back where they were.')
                $moved = 0; $movedBytes = [int64]0
                foreach ($n in $sel) {
                    $f = $big[$n - 1]
                    $sub = Split-Path (Split-Path $f.FullName -Parent) -Leaf
                    $dd = Join-Path $destRoot $sub
                    try {
                        New-Item -ItemType Directory -Path $dd -Force -ErrorAction Stop | Out-Null
                        $dest = Join-Path $dd $f.Name
                        if (Test-Path -LiteralPath $dest) { $dest = Join-Path $dd ((Get-Date -Format 'HHmmss') + '-' + $f.Name) }
                        Move-Item -LiteralPath $f.FullName -Destination $dest -ErrorAction Stop
                        if ((Test-Path -LiteralPath $dest) -and -not (Test-Path -LiteralPath $f.FullName)) {
                            $moved++; $movedBytes += $f.Length
                            [void]$undo.Add('move /Y "' + $dest + '" "' + $f.FullName + '"')
                            Good ('   Moved: ' + $f.Name)
                            Act 'تم' ('نقلت (من غير حذف) ' + $f.FullName + '  ->  ' + $dest)
                        } else { Warn ('   Not confirmed: ' + $f.Name); Act 'فشل' ('مقدرتش أتأكد من نقل: ' + $f.FullName) }
                    } catch { Warn ('   Could not move: ' + $f.Name); Act 'فشل' ('معرفتش أنقل: ' + $f.FullName) }
                }
                if ($moved -gt 0) {
                    [void]$undo.Add('pause')
                    try { [IO.File]::WriteAllLines((Join-Path $destRoot 'Undo-Move.bat'), [string[]]$undo, (New-Object System.Text.UTF8Encoding($false))) } catch { }
                    Good ('Moved ' + $moved + ' file(s), ' + (Fmt $movedBytes) + '. To put back: D:\Moved-From-C\Undo-Move.bat')
                    Note 'لو عايز ترجّع الملفات اللي اتنقلت: شغّل D:\Moved-From-C\Undo-Move.bat'
                }
            } else { Act 'اتخطى' 'نقل الملفات الكبيرة: اخترتها بس رفضت التأكيد، مفيش حاجة اتنقلت.' }
        }
    }
    Write-Host ''
    Say 'Ideas for later (nothing done by this tool):'
    Say ' - Settings > System > Storage > "Change where new content is saved":'
    Say '   set new documents / pictures / videos to D:.'
    Say ' - Right-click Downloads > Properties > Location > Move, to D:\Downloads.'
    Say ' - Install big new programs and games on D:.'
    Note 'أفكار لتوفير مساحة C (مش اتعملت): من Settings > System > Storage غيّر مكان حفظ المستندات والصور والفيديو لـ D، وانقل مجلد Downloads لـ D من Properties > Location، وسطّب البرامج والألعاب الكبيرة على D.'
    if (Test-Path -LiteralPath (Join-Path $env:SystemDrive 'Windows.old')) {
        Say ' - A Windows.old folder exists. Disk Cleanup can remove it safely, but only you should decide.'
        Note 'فيه مجلد Windows.old على C. ممكن تنضّفه من Disk Cleanup لو مش محتاج الرجوع لنسخة ويندوز القديمة، بس القرار ليك.'
    }
}
if ($ProceedChanges) {
    if (Ask 'Do you want to look at moving big files from C: to D: now?') { Step-Move }
    else { Act 'اتخطى' 'نقل الملفات من C لـ D: اخترت تتخطاه.' }
}

# ---------------------------------------------------------------------
#  STEP 4 - Startup programs (turn off only, never remove)
# ---------------------------------------------------------------------
$AppRoot  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
$AppRootM = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
$RunDefs = @(
    @{ Label = 'Run (this user)';         Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';              Approved = ($AppRoot + '\Run') },
    @{ Label = 'Run (all users)';         Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run';              Approved = ($AppRootM + '\Run') },
    @{ Label = 'Run (all users, 32-bit)'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = ($AppRootM + '\Run32') }
)
$FolderDefs = @()
try { $d1 = [Environment]::GetFolderPath('Startup'); if ($d1) { $FolderDefs += @{ Label = 'Startup folder (this user)'; Dir = $d1; Approved = ($AppRoot + '\StartupFolder') } } } catch { }
try { $d2 = [Environment]::GetFolderPath('CommonStartup'); if ($d2) { $FolderDefs += @{ Label = 'Startup folder (all users)'; Dir = $d2; Approved = ($AppRootM + '\StartupFolder') } } } catch { }

function Test-ItemEnabled($it) {
    try {
        if (Test-Path -LiteralPath $it.Approved) {
            $k = Get-Item -LiteralPath $it.Approved
            $b = $k.GetValue($it.Name)
            if ($b -is [byte[]] -and $b.Length -gt 0) { return (($b[0] -band 1) -eq 0) }
        }
    } catch { }
    return $true
}
function Set-ItemEnabled($it, [bool]$enable) {
    try {
        if (-not (Test-Path -LiteralPath $it.Approved)) { New-Item -Path $it.Approved -Force | Out-Null }
        if ($enable) { $bytes = [byte[]](2,0,0,0,0,0,0,0,0,0,0,0) }
        else {
            $ft = [BitConverter]::GetBytes([int64](Get-Date).ToFileTime())
            $bytes = [byte[]](@(3,0,0,0) + $ft)
        }
        Set-ItemProperty -LiteralPath $it.Approved -Name $it.Name -Value $bytes -Type Binary -ErrorAction Stop
        return $true
    } catch { return $false }
}
function Get-StartupItems {
    $items = New-Object System.Collections.ArrayList
    foreach ($d in $RunDefs) {
        if (Test-Path -LiteralPath $d.Path) {
            $k = Get-Item -LiteralPath $d.Path
            foreach ($vn in $k.GetValueNames()) {
                if ($vn -eq '') { continue }
                [void]$items.Add([pscustomobject]@{ Name = [string]$vn; Cmd = [string]$k.GetValue($vn); Approved = $d.Approved; Where = $d.Label; Enabled = $true })
            }
        }
    }
    foreach ($sf in $FolderDefs) {
        if (Test-Path -LiteralPath $sf.Dir) {
            Get-ChildItem -LiteralPath $sf.Dir -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object {
                [void]$items.Add([pscustomobject]@{ Name = [string]$_.Name; Cmd = [string]$_.FullName; Approved = $sf.Approved; Where = $sf.Label; Enabled = $true })
            }
        }
    }
    foreach ($it in $items) { $it.Enabled = (Test-ItemEnabled $it) }
    return ,$items
}
function Get-Advice($it) {
    $s = $it.Name + ' ' + $it.Cmd
    if ($s -match 'SecurityHealth')            { return @('KEEP',  'Windows Security icon. Keep it on.') }
    if ($s -match 'TeamsMachineInstaller')     { return @('OFF',   'Teams installer helper. Safe to turn off.') }
    if ($s -match 'Teams')                     { return @('OFF',   'Teams. Safe to turn off (you can still open it by hand).') }
    if ($s -match 'OneDrive')                  { return @('MAYBE', 'OneDrive sync. Turn off only if you do not use it.') }
    if ($s -match 'MicrosoftEdgeAutoLaunch|msedge') { return @('OFF', 'Edge pre-launch. Safe to turn off.') }
    if ($s -match 'GoogleChromeAutoLaunch|chrome')  { return @('OFF', 'Chrome pre-launch. Safe to turn off.') }
    if ($s -match 'vmware')                    { return @('OFF',   'VMware tray icon. Safe to turn off.') }
    return @('?', 'Unknown program. Leave it unless you know it.')
}

$StartupFinal = $null

function Step-Startup {
    Head '4' 'Programs that open when Windows starts'
    Say 'Choose which ones to TURN OFF at startup. They are only switched off:'
    Say 'nothing is uninstalled, no file is deleted, and you can switch them back on.'
    Say 'This is the same switch Task Manager > Startup uses.'
    $items = Get-StartupItems
    if ($items.Count -eq 0) {
        Say 'No startup programs found in the usual places.'
        Act 'معلومة' 'مالقيتش برامج بدء تشغيل في الأماكن المعتادة.'
        return
    }
    Write-Host ''
    $i = 0
    foreach ($it in $items) {
        $i++
        $adv = Get-Advice $it
        $state = 'ON '
        if (-not $it.Enabled) { $state = 'OFF' }
        $tag = $adv[0]
        $line = ('  ' + $i.ToString().PadLeft(2) + ')  [' + $state + ']  ' + $it.Name)
        if ($tag -eq 'KEEP') { Write-Host $line -ForegroundColor Green }
        elseif ($tag -eq 'OFF') { Write-Host $line -ForegroundColor Yellow }
        else { Write-Host $line }
        Say ('        ' + $adv[1])
    }
    $script:StartupFinal = $items
    Write-Host ''
    Say 'Type numbers to SWITCH (ON becomes OFF, OFF becomes ON). Example: 1 3 5'
    Say 'Type R to switch off everything marked "safe to turn off". Enter = change nothing.'
    $in = Read-Host '  Your choice'
    if (-not $in -or $in.Trim() -eq '') {
        Act 'اتخطى' 'برامج بدء التشغيل: معملتش أي تغيير.'
        return
    }
    $sel = New-Object System.Collections.ArrayList
    if ($in.Trim().ToUpper() -eq 'R') {
        $j = 0
        foreach ($it in $items) { $j++; $a = Get-Advice $it; if ($a[0] -eq 'OFF' -and $it.Enabled) { [void]$sel.Add($j) } }
    } else {
        foreach ($tok in ($in -split '[,\s]+')) {
            if ($tok -match '^\d+$') { $n = [int]$tok; if ($n -ge 1 -and $n -le $items.Count -and -not $sel.Contains($n)) { [void]$sel.Add($n) } }
        }
    }
    if ($sel.Count -eq 0) {
        Say 'Nothing selected.'
        Act 'اتخطى' 'برامج بدء التشغيل: مفيش اختيار صالح، معملتش تغيير.'
        return
    }
    Write-Host ''
    Say 'About to switch:'
    foreach ($n in $sel) {
        $it = $items[$n - 1]
        $to = 'OFF'
        if (-not $it.Enabled) { $to = 'ON' }
        Say ('   ' + $it.Name + '   ->   ' + $to)
    }
    if (-not (Ask 'Apply these changes?')) {
        Act 'اتخطى' 'برامج بدء التشغيل: رفضت التأكيد، معملتش تغيير.'
        return
    }
    # backup of the startup registry keys first
    $bk = Join-Path $OutDir ('Startup-Backup-' + $Stamp + '.reg')
    $tmpDir = Join-Path $env:TEMP ('wfbk' + $Stamp)
    try {
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
        $keys = @('HKCU\Software\Microsoft\Windows\CurrentVersion\Run','HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run','HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run','HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved','HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved')
        $n2 = 0
        foreach ($k in $keys) { $n2++; cmd.exe /c ('reg export "' + $k + '" "' + (Join-Path $tmpDir ($n2.ToString() + '.reg')) + '" /y') | Out-Null }
        $all = New-Object System.Collections.ArrayList
        [void]$all.Add('Windows Registry Editor Version 5.00')
        foreach ($f in (Get-ChildItem -LiteralPath $tmpDir -Filter '*.reg' | Sort-Object Name)) {
            $lines = Get-Content -LiteralPath $f.FullName | Select-Object -Skip 1
            foreach ($l in $lines) { [void]$all.Add($l) }
        }
        [IO.File]::WriteAllLines($bk, [string[]]$all, [System.Text.Encoding]::Unicode)
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        Say ('Backup of startup settings saved: ' + $bk)
        Note ('نسخة احتياطية من إعدادات بدء التشغيل: ' + $bk + ' (كليك يمين > Merge لو عايز ترجّع الإعدادات زي ما كانت).')
    } catch { }
    foreach ($n in $sel) {
        $it = $items[$n - 1]
        $want = (-not $it.Enabled)
        if (Set-ItemEnabled $it $want) {
            $it.Enabled = $want
            if ($want) { Good ('   ' + $it.Name + ' -> ON'); Act 'تم' ('رجّعت تشغيل "' + $it.Name + '" عند بدء الويندوز.') }
            else { Good ('   ' + $it.Name + ' -> OFF'); Act 'تم' ('منعت "' + $it.Name + '" يفتح لوحده عند بدء الويندوز (تعطيل بس، البرنامج لسه متسطّب ومفيش حاجة اتمسحت).') }
        } else {
            Warn ('   Could not change: ' + $it.Name)
            Act 'فشل' ('معرفتش أغيّر حالة "' + $it.Name + '".')
        }
    }
    Say 'The change shows from the next restart. To switch back on: run this tool again'
    Say 'and pick the number again, or use Task Manager > Startup > Enable.'
    Note 'عشان ترجّع برنامج بدء تشغيل: شغّل الملف تاني واختار رقمه (هيتحول من OFF لـ ON)، أو من Task Manager > Startup > Enable.'
}
if ($ProceedChanges) {
    if (Ask 'Do you want to choose startup programs to turn off now?') { Step-Startup }
    else { Act 'اتخطى' 'برامج بدء التشغيل: اخترت تتخطاها.' }
}

# ---------------------------------------------------------------------
#  STEP 5 - Wi-Fi driver (information only)
# ---------------------------------------------------------------------
$WifiInfo = New-Object System.Collections.ArrayList
$IntelUrl = 'https://www.intel.com/content/www/us/en/download/777192/intel-wireless-wi-fi-drivers-for-intel-dual-band-wireless-ac-8260-and-intel-dual-band-wireless-ac-8265.html'
$HpUrl    = 'https://support.hp.com/us-en/drivers/hp-probook-650-g3-notebook-pc/11623696'
function Step-Wifi {
    Head '5' 'Wi-Fi driver (information only, nothing is installed)'
    $drv = @(Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceClass -eq 'NET' -and ($_.DeviceName -like '*Wireless*' -or $_.DeviceName -like '*Wi-Fi*' -or $_.DeviceName -like '*WiFi*' -or $_.DeviceName -like '*8265*') })
    if ($drv.Count -eq 0) {
        Warn 'No Wi-Fi adapter driver found.'
        [void]$WifiInfo.Add('مالقيتش درايفر واي فاي.')
    }
    foreach ($d in $drv) {
        $dt = ''
        try { if ($d.DriverDate) { $dt = ([datetime]$d.DriverDate).ToString('yyyy-MM-dd') } } catch { }
        Say ('Adapter  : ' + $d.DeviceName)
        Say ('Version  : ' + $d.DriverVersion)
        Say ('Date     : ' + $dt)
        Say ('Provider : ' + $d.DriverProviderName)
        [void]$WifiInfo.Add('الكارت: ' + $d.DeviceName)
        [void]$WifiInfo.Add('إصدار الدرايفر الحالي: ' + $d.DriverVersion)
        [void]$WifiInfo.Add('تاريخ الدرايفر: ' + $dt)
        [void]$WifiInfo.Add('الشركة: ' + $d.DriverProviderName)
    }
    $na = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -like '*Wireless*' -or $_.InterfaceDescription -like '*Wi-Fi*' })
    foreach ($a in $na) { Say ('Status   : ' + $a.Name + ' = ' + $a.Status + ', speed ' + $a.LinkSpeed); [void]$WifiInfo.Add('حالة الكارت: ' + $a.Name + ' = ' + $a.Status + ' / السرعة ' + $a.LinkSpeed) }
    try {
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = (Get-Date).AddDays(-7); Level = 1,2,3 } -MaxEvents 5000 -ErrorAction Stop | Where-Object { $_.ProviderName -like 'Netwtw*' -or $_.ProviderName -like '*WLAN*' })
        Say ('Wi-Fi errors/warnings in the last 7 days: ' + $ev.Count)
        [void]$WifiInfo.Add('أخطاء وتحذيرات الواي فاي في آخر 7 أيام: ' + $ev.Count)
    } catch { }
    Write-Host ''
    Say 'Where to get the OFFICIAL update (download it yourself, this tool does not):'
    Say ('  Intel : ' + $IntelUrl)
    Say ('  HP    : ' + $HpUrl)
    Say 'Pick the Windows 10 64-bit package, run the installer, then restart.'
    [void]$WifiInfo.Add('التحديث الرسمي من إنتل: ' + $IntelUrl)
    [void]$WifiInfo.Add('أو من صفحة HP لجهازك: ' + $HpUrl)
    [void]$WifiInfo.Add('نزّل نسخة Windows 10 64-bit، شغّل الملف، وبعدها Restart. الأداة دي مش بتنزّل ولا بتثبّت حاجة.')
    Act 'معلومة' 'درايفر الواي فاي: عرضتلك الإصدار الحالي واللينك الرسمي للتحديث (من غير تنزيل أو تثبيت).'
    if (Ask 'Open the Intel download page in your browser now? (opens a page only)') {
        try { Start-Process $IntelUrl } catch { }
    }
}
Step-Wifi

# ---------------------------------------------------------------------
#  STEP 5B - Developer tweaks (each one asks, each one can be undone)
# ---------------------------------------------------------------------
$DevRestart = $false
function Step-Dev {
    Head '5B' 'Developer speed-ups (optional, each asks first, all reversible)'

    # ---- 1) Defender exclusions for project folders ----
    Write-Host ''
    Say 'A) Windows Defender: skip your project folders when scanning'
    Say '   Why: Defender scans every file inside node_modules and slows builds.'
    Say '   Trade-off: files in the excluded folders are NOT scanned for viruses,'
    Say '   so only exclude folders where you keep your own code.'
    $cands = New-Object System.Collections.ArrayList
    $roots = @(
        (Join-Path $env:USERPROFILE 'source\repos'), (Join-Path $env:USERPROFILE 'repos'), (Join-Path $env:USERPROFILE 'projects'),
        (Join-Path $env:USERPROFILE 'Projects'), (Join-Path $env:USERPROFILE 'dev'), (Join-Path $env:USERPROFILE 'code'),
        (Join-Path $env:USERPROFILE 'Documents\GitHub'), (Join-Path $env:USERPROFILE 'Documents\Projects'),
        'D:\projects', 'D:\Projects', 'D:\dev', 'D:\Dev', 'D:\code', 'D:\Code', 'D:\repos', 'D:\Repos', 'D:\GitHub', 'D:\www', 'C:\xampp\htdocs', 'C:\projects', 'C:\dev'
    )
    foreach ($r in $roots) { if ((Test-Path -LiteralPath $r) -and -not $cands.Contains($r)) { [void]$cands.Add($r) } }
    $existing = @()
    try { $existing = @((Get-MpPreference -ErrorAction Stop).ExclusionPath) } catch { }
    if ($cands.Count -eq 0) { Say '   No usual project folder found.' }
    else {
        Say '   Folders found:'
        $i = 0
        foreach ($c in $cands) { $i++; $tag = ''; if ($existing -contains $c) { $tag = '  (already excluded)' }; Say ('    ' + $i.ToString().PadLeft(2) + ')  ' + $c + $tag) }
    }
    Say '   Type numbers to exclude (example: 1 2), or paste a full folder path, or Enter = skip.'
    $in = Read-Host '  Your choice'
    $paths = New-Object System.Collections.ArrayList
    if ($in -and $in.Trim() -ne '') {
        $t = $in.Trim().Trim('"')
        if ($t -match '^[A-Za-z]:\\') { [void]$paths.Add($t.TrimEnd('\')) }
        else {
            foreach ($tok in ($t -split '[,\s]+')) {
                if ($tok -match '^\d+$') { $n = [int]$tok; if ($n -ge 1 -and $n -le $cands.Count -and -not $paths.Contains($cands[$n - 1])) { [void]$paths.Add([string]$cands[$n - 1]) } }
            }
        }
    }
    $okPaths = New-Object System.Collections.ArrayList
    $badRe = '^(?i)[A-Z]:$|^[A-Z]:\\(Windows|Program Files|Program Files \(x86\)|Users|ProgramData)?$|\\Users\\[^\\]+$|\\(Downloads|Desktop|Documents)$'
    foreach ($p in $paths) {
        if ($p -match $badRe) { Warn ('   Too broad, skipped: ' + $p); continue }
        if (-not (Test-Path -LiteralPath $p)) { Warn ('   Folder not found, skipped: ' + $p); continue }
        if ($existing -contains $p) { Say ('   Already excluded: ' + $p); continue }
        [void]$okPaths.Add($p)
    }
    if ($okPaths.Count -eq 0) {
        Act 'اتخطى' 'استثناء مجلدات المشاريع من فحص Defender: متعملش (مفيش اختيار صالح أو رفضت).'
    } else {
        Write-Host ''
        Say '   These folders will be skipped by Defender scans:'
        foreach ($p in $okPaths) { Say ('     - ' + $p) }
        Say '   Security cost: viruses inside them will not be caught by scans.'
        if (Ask '   Add these exclusions?') {
            $undoL = New-Object System.Collections.ArrayList
            [void]$undoL.Add('@echo off'); [void]$undoL.Add('chcp 65001 >nul'); [void]$undoL.Add('rem Removes the Defender exclusions added by Windows Fix Tool.')
            $addedN = 0
            foreach ($p in $okPaths) {
                try {
                    Add-MpPreference -ExclusionPath $p -ErrorAction Stop
                    $addedN++
                    [void]$undoL.Add('powershell -NoProfile -Command "Remove-MpPreference -ExclusionPath ''' + $p.Replace("'", "''") + '''"')
                    Good ('   Excluded: ' + $p)
                    Act 'تم' ('ضفت استثناء من فحص Defender للمجلد: ' + $p)
                } catch { Warn ('   Could not add: ' + $p + ' (Defender may be managed by another antivirus)'); Act 'فشل' ('معرفتش أضيف استثناء Defender لـ ' + $p) }
            }
            if ($addedN -gt 0) {
                [void]$undoL.Add('pause')
                $uf = Join-Path $OutDir ('Undo-Defender-Exclusions-' + $Stamp + '.bat')
                try { [IO.File]::WriteAllLines($uf, [string[]]$undoL, (New-Object System.Text.UTF8Encoding($false))) } catch { }
                Say ('   To undo: run ' + $uf)
                Note ('للتراجع عن استثناءات Defender: شغّل الملف ' + $uf + ' (أو Windows Security > Virus & threat protection > Exclusions وشيل المجلد).')
            }
        } else { Act 'اتخطى' 'استثناء Defender: رفضت التأكيد، مفيش حاجة اتضافت.' }
    }

    # ---- 2) Long paths ----
    Write-Host ''
    Say 'B) Long paths: lets Windows use file paths longer than 260 characters'
    Say '   Why: stops "path too long" errors with npm / node_modules.'
    Say '   Needs a restart to work. Undo: set the value back to 0.'
    $lpKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
    $lpOld = $null
    try { $lpOld = (Get-ItemProperty -LiteralPath $lpKey -Name LongPathsEnabled -ErrorAction Stop).LongPathsEnabled } catch { }
    if ($lpOld -eq 1) {
        Say '   Already enabled. Nothing to do.'
        Act 'معلومة' 'Long Paths كان متفعّل بالفعل.'
    } elseif (Ask '   Turn on LongPathsEnabled?') {
        try {
            Set-ItemProperty -LiteralPath $lpKey -Name LongPathsEnabled -Value 1 -Type DWord -ErrorAction Stop
            $script:DevRestart = $true
            $was = 'مكانش موجود'
            if ($null -ne $lpOld) { $was = [string]$lpOld }
            Good '   Enabled. It starts working after the restart.'
            Act 'تم' ('فعّلت LongPathsEnabled في الريجستري (القيمة القديمة: ' + $was + '). بيشتغل بعد Restart.')
            Note 'للتراجع عن Long Paths: غيّر قيمة LongPathsEnabled لـ 0 في HKLM\SYSTEM\CurrentControlSet\Control\FileSystem واعمل Restart.'
        } catch { Warn '   Could not change it.'; Act 'فشل' 'معرفتش أفعّل LongPathsEnabled.' }
    } else { Act 'اتخطى' 'Long Paths: رفضت التفعيل.' }

    # ---- 3) VS Code settings ----
    Write-Host ''
    Say 'C) VS Code: lighter settings (minimap off, telemetry off, smooth scrolling off)'
    Say '   Your other settings stay as they are. A backup copy is made first.'
    $vsDir = Join-Path $env:APPDATA 'Code\User'
    $vsFile = Join-Path $vsDir 'settings.json'
    $want = @(
        @{ Key = 'editor.minimap.enabled';     Val = 'false' },
        @{ Key = 'telemetry.telemetryLevel';   Val = '"off"' },
        @{ Key = 'editor.smoothScrolling';     Val = 'false' }
    )
    if (-not (Test-Path -LiteralPath $vsDir)) {
        Say '   VS Code user settings folder not found. Skipping.'
        Act 'اتخطى' 'إعدادات VS Code: مالقيتش مجلد إعدادات المستخدم (غالباً VS Code مش متسطّب أو متفتحش قبل كده).'
    } else {
        $text = ''
        $fileExists = Test-Path -LiteralPath $vsFile
        if ($fileExists) { try { $text = [IO.File]::ReadAllText($vsFile) } catch { } }
        $toAdd = @()
        $already = @()
        foreach ($w in $want) {
            if ($text -match ('"' + [regex]::Escape($w.Key) + '"\s*:')) { $already += $w.Key } else { $toAdd += $w }
        }
        foreach ($k in $already) { Say ('   Already present, left untouched: ' + $k) }
        if ($toAdd.Count -eq 0) {
            Act 'معلومة' 'إعدادات VS Code: القيم التلاتة موجودة بالفعل عندك، معدلتش حاجة.'
        } else {
            Say '   Will add:'
            foreach ($w in $toAdd) { Say ('     "' + $w.Key + '": ' + $w.Val) }
            if (Ask '   Apply to VS Code settings.json?') {
                try {
                    $nl = "`r`n"
                    if ($text -and $text.IndexOf("`r`n") -lt 0 -and $text.IndexOf("`n") -ge 0) { $nl = "`n" }
                    if ($fileExists) {
                        $bak = $vsFile + '.bak-' + $Stamp
                        Copy-Item -LiteralPath $vsFile -Destination $bak -ErrorAction Stop
                        Say ('   Backup: ' + $bak)
                    }
                    $addLines = @()
                    foreach ($w in $toAdd) { $addLines += ('    "' + $w.Key + '": ' + $w.Val) }
                    $block = $addLines -join (',' + $nl)
                    $newText = $null
                    if (-not $fileExists -or $text.Trim() -eq '') {
                        $newText = '{' + $nl + $block + $nl + '}' + $nl
                    } else {
                        $last = $text.LastIndexOf('}')
                        if ($last -lt 0) { throw 'settings.json has no closing brace' }
                        $head = $text.Substring(0, $last).TrimEnd()
                        $tail = $text.Substring($last)
                        $sepc = ','
                        if ($head.EndsWith('{') -or $head.EndsWith(',')) { $sepc = '' }
                        $newText = $head + $sepc + $nl + $block + $nl + $tail
                    }
                    [IO.File]::WriteAllText($vsFile, $newText, (New-Object System.Text.UTF8Encoding($false)))
                    Good '   VS Code settings updated.'
                    $names = ($toAdd | ForEach-Object { $_.Key }) -join ', '
                    if ($fileExists) {
                        Act 'تم' ('ضفت في settings.json بتاع VS Code: ' + $names + ' (من غير ما أمسح أي إعداد عندك). النسخة الاحتياطية: ' + $bak)
                        Note ('للتراجع عن إعدادات VS Code: انسخ ' + $bak + ' فوق settings.json.')
                    } else {
                        Act 'تم' ('عملت settings.json جديد لـ VS Code فيه: ' + $names)
                        Note 'للتراجع عن إعدادات VS Code: شيل السطور التلاتة من settings.json.'
                    }
                } catch { Warn ('   Could not update settings: ' + $_.Exception.Message); Act 'فشل' 'معرفتش أعدّل settings.json بتاع VS Code (الملف الأصلي متلمسش لو النسخة الاحتياطية فشلت).' }
            } else { Act 'اتخطى' 'إعدادات VS Code: رفضت التعديل.' }
        }
    }
}
if ($ProceedChanges) {
    Write-Host ''
    if (Ask 'Do you want to see the developer speed-ups (Defender folders, long paths, VS Code)?') { Step-Dev }
    else { Act 'اتخطى' 'تحسينات المبرمج (Defender / Long Paths / VS Code): اخترت تتخطاها.' }
}

# ---------------------------------------------------------------------
#  STEP 6 - DISM + SFC (long, asks first)
# ---------------------------------------------------------------------
$RepairResult = New-Object System.Collections.ArrayList
function Run-SfcQuiet {
    $out = Join-Path $env:TEMP ('wfsfc_' + [Guid]::NewGuid().ToString('N') + '.txt')
    $p = Start-Process -FilePath $env:ComSpec -ArgumentList ('/c sfc /scannow > "' + $out + '" 2>&1') -WindowStyle Hidden -PassThru
    $t0 = Get-Date
    while (-not $p.HasExited) {
        Start-Sleep -Seconds 20
        Write-Host ('    ... SFC is working, ' + [int]((Get-Date) - $t0).TotalMinutes + ' min so far')
    }
    $p.WaitForExit()
    $code = $p.ExitCode
    $text = ''
    try {
        $b = [IO.File]::ReadAllBytes($out)
        $text = [Text.Encoding]::Unicode.GetString($b)
        if ($text -notmatch '[A-Za-z]{4}') { $text = [Text.Encoding]::Default.GetString($b) }
        $text = $text -replace "`0", ''
        Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
    } catch { }
    return @{ Code = $code; Text = $text }
}
function Step-Repair {
    Head '6' 'Repair Windows files: DISM + SFC (long step)'
    if ($RebootPending) {
        Warn 'SKIPPED for now: Windows is waiting for a restart.'
        Warn 'DISM/SFC give wrong results (or fail) while updates are pending.'
        Write-Host ''
        Warn '>>> 1) Restart the PC now (Restart, not Shut down).'
        Warn '>>> 2) Run this file again, and say Y at this step.'
        Set-State 'DismSfcPending' '1'
        Act 'اتخطى' 'DISM و SFC: اتأجلوا لأن ويندوز مستني Restart. اعمل Restart وبعدها شغّل الملف تاني وكمّل.'
        return
    }
    Say 'This runs two Windows repair tools:'
    Say '  1. DISM /RestoreHealth  - repairs the Windows component store (needs internet)'
    Say '  2. SFC /scannow         - repairs damaged system files'
    Say 'Together they usually take 20 to 60 minutes. The PC stays usable, but'
    Say 'keep it plugged in and do not close this window. They only repair'
    Say 'Windows files; your own files are never touched.'
    if (-not (Ask 'Run DISM + SFC now?')) {
        Act 'اتخطى' 'DISM و SFC: رفضت تشغّلهم دلوقتي.'
        Note 'لسه محتاج تشغّل DISM و SFC في وقت تاني: شغّل الملف وقول Y في الخطوة 6.'
        return
    }
    Write-Host ''
    Say '[1/2] DISM /Online /Cleanup-Image /RestoreHealth'
    & dism.exe /Online /Cleanup-Image /RestoreHealth
    $dc = $LASTEXITCODE
    if ($dc -eq 0) { Good 'DISM finished OK.'; [void]$RepairResult.Add('DISM: خلص تمام (exit code 0).'); Act 'تم' 'شغّلت DISM /RestoreHealth وخلص بنجاح.' }
    else { Warn ('DISM ended with code ' + $dc); [void]$RepairResult.Add('DISM: خلص بكود ' + $dc + ' (تفاصيل: C:\Windows\Logs\DISM\dism.log).'); Act 'فشل' ('DISM خلص بكود ' + $dc + '. التفاصيل في C:\Windows\Logs\DISM\dism.log') }
    Write-Host ''
    Say '[2/2] SFC /scannow  (the slow one, please wait)'
    $sfc = Run-SfcQuiet
    $txt = [string]$sfc.Text
    $verdict = ''
    if ($txt -match 'did not find any integrity violations') { $verdict = 'SFC: مالقاش أي ملفات ويندوز تالفة.'; Good 'SFC: no integrity violations.'; Act 'تم' 'شغّلت SFC /scannow: مالقاش ملفات تالفة.' }
    elseif ($txt -match 'successfully repaired') { $verdict = 'SFC: لقى ملفات تالفة وصلّحها.'; Good 'SFC: found and repaired files.'; Act 'تم' 'شغّلت SFC /scannow: لقى ملفات تالفة وصلّحها.' }
    elseif ($txt -match 'unable to fix') { $verdict = 'SFC: لقى ملفات تالفة ومقدرش يصلّح بعضها (التفاصيل في C:\Windows\Logs\CBS\CBS.log).'; Warn 'SFC: some files could not be repaired. See C:\Windows\Logs\CBS\CBS.log'; Act 'فشل' 'SFC لقى ملفات تالفة ومقدرش يصلّح بعضها. التفاصيل في C:\Windows\Logs\CBS\CBS.log' }
    else {
        $verdict = 'SFC: خلص بكود ' + $sfc.Code + ' (النتيجة بالتفصيل في C:\Windows\Logs\CBS\CBS.log).'
        Say ('SFC finished with code ' + $sfc.Code)
        Act 'معلومة' ('SFC خلص بكود ' + $sfc.Code + '. التفاصيل في C:\Windows\Logs\CBS\CBS.log')
    }
    [void]$RepairResult.Add($verdict)
    Set-State 'DismSfcPending' $null
}
Step-Repair

# ---------------------------------------------------------------------
#  Report (Arabic, right-to-left)
# ---------------------------------------------------------------------
$FreeC1 = Get-FreeBytes $SysLetter
$FreeD1 = Get-FreeBytes 'D'
$RLM = [string][char]0x200F
function Compose-Report {
    $sep  = '=' * 62
    $o = New-Object System.Collections.Generic.List[string]
    $o.Add($sep)
    $o.Add('  تقرير أداة إصلاح ويندوز  (TITAN Digital)  -  نسخة ' + $ToolVer)
    $o.Add($sep)
    $o.Add('  التاريخ والوقت : ' + $StartTime.ToString('yyyy-MM-dd HH:mm'))
    $o.Add('  الجهاز         : ' + $Model)
    $o.Add('  ويندوز         : ' + $OsName + ' (build ' + $OsBuild + ')')
    $o.Add('  المساحة الفاضية على C : قبل ' + (Fmt $FreeC0) + '  /  بعد ' + (Fmt $FreeC1))
    if ($FreeD0 -ge 0) { $o.Add('  المساحة الفاضية على D : قبل ' + (Fmt $FreeD0) + '  /  بعد ' + (Fmt $FreeD1)) }
    $o.Add('')
    $o.Add($sep)
    $o.Add('  اللي اتعمل بالظبط')
    $o.Add($sep)
    if ($Actions.Count -eq 0) { $o.Add('  مفيش أي حاجة اتعملت.') }
    foreach ($a in $Actions) { $o.Add('  [' + $a.S + ']  ' + $a.T) }
    $o.Add('')
    $o.Add('  ملاحظة: مفيش ملفات شخصية اتمسحت، ومفيش برنامج اتشال، ومفيش خدمة أساسية اتعطلت.')
    $o.Add('')
    if ($StartupFinal) {
        $o.Add($sep)
        $o.Add('  برامج بدء التشغيل (الحالة دلوقتي)')
        $o.Add($sep)
        foreach ($it in $StartupFinal) {
            $st = 'شغّال'
            if (-not $it.Enabled) { $st = 'متعطّل' }
            $o.Add('  ' + $st + '  :  ' + $it.Name)
        }
        $o.Add('  (التعطيل مش حذف. البرنامج لسه موجود وترجّعه في أي وقت.)')
        $o.Add('')
    }
    if ($WifiInfo.Count -gt 0) {
        $o.Add($sep)
        $o.Add('  درايفر الواي فاي')
        $o.Add($sep)
        foreach ($w in $WifiInfo) { $o.Add('  ' + $w) }
        $o.Add('')
    }
    if ($RepairResult.Count -gt 0) {
        $o.Add($sep)
        $o.Add('  نتيجة DISM و SFC')
        $o.Add($sep)
        foreach ($r in $RepairResult) { $o.Add('  ' + $r) }
        $o.Add('')
    }
    if ($Notes.Count -gt 0) {
        $o.Add($sep)
        $o.Add('  ملاحظات وإزاي ترجّع')
        $o.Add($sep)
        foreach ($n in $Notes) { $o.Add('  - ' + $n) }
        $o.Add('  - للرجوع بالنظام كله: اضغط Win+R واكتب rstrui واختار نقطة "TITAN WinFix before changes".')
        $o.Add('')
    }
    $o.Add($sep)
    $o.Add('  الخطوة الجاية (مهم)')
    $o.Add($sep)
    if ($RebootPending) {
        $o.Add('  1. اعمل Restart للجهاز دلوقتي (Restart مش Shut down). ويندوز مستني الريستارت عشان يكمّل التحديثات.')
        $o.Add('  2. بعد ما يفتح، شغّل ملف الإصلاح تاني كمسؤول.')
        $o.Add('  3. قول Y في خطوة DISM و SFC (الخطوة 6) عشان يكمّلوا. وهينضّف كاش التحديثات كمان لو وافقت.')
    } else {
        $o.Add('  1. اعمل Restart للجهاز عشان تتفعّل تغييرات بدء التشغيل.')
        $o.Add('  2. لو لسه معملتش DISM و SFC: شغّل الملف تاني وقول Y في الخطوة 6.')
    }
    $o.Add('  3. ابعتلي الملف ده (' + $ReportPath + ') زي ما هو.')
    $o.Add($sep)
    return $o
}
function Save-Report {
    try {
        $lines = @(Compose-Report)
        $fixed = New-Object System.Collections.Generic.List[string]
        foreach ($l in $lines) {
            if ($l -match '[\u0600-\u06FF]') { $fixed.Add($RLM + $l) } else { $fixed.Add($l) }
        }
        $text = ($fixed -join "`r`n") + "`r`n"
        [IO.File]::WriteAllText($ReportPath, $text, (New-Object System.Text.UTF8Encoding($true)))
        return $true
    } catch { Write-Host ('  [warn] could not write the report: ' + $_.Exception.Message); return $false }
}

Write-Host ''
Write-Host '  ----------------------------------------------------------'
Write-Host '   ALL DONE' -ForegroundColor Cyan
Write-Host '  ----------------------------------------------------------'
$saved = Save-Report
if ($saved) {
    Good ('Report saved: ' + $ReportPath)
    try { Start-Process notepad.exe -ArgumentList ('"' + $ReportPath + '"') } catch { }
}
Write-Host ''
if ($RebootPending) {
    Warn '  IMPORTANT: Restart the PC (Restart, not Shut down).'
    Warn '  After it starts, run this file again as administrator'
    Warn '  to finish DISM + SFC (Step 6).'
} else {
    Say 'Restart the PC once so the startup / long-path changes take effect.'
}
Write-Host ''
if (Ask 'Restart the PC now? (It waits 60 seconds. Save your work first.)') {
    cmd.exe /c 'shutdown /r /t 60 /c "Windows Fix Tool: restarting in 60 seconds"' | Out-Null
    Say 'Restart in 60 seconds. To cancel, run:  shutdown /a'
}
Write-Host ''
Read-Host '  Press Enter to close' | Out-Null
exit 0

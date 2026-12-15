# install_headunit.ps1
# Sets up a rooted Android tablet as a head unit over adb:
#   - installs the bt_a2dp_sink Magisk module (Bluetooth receiver)
#   - installs the newest LiteDash and Open Headunit APKs from APKs\
#   - optionally installs Shizuku, RootlessJamesDSP and the Magisk app
#   - offers to reboot, then lists the steps that have to be done by hand
#
# Run APKs\RUN-THIS_fetch_apks.bat first to download the APKs.
#
#   double-click install_headunit.bat
#   or: powershell -ExecutionPolicy Bypass -File .\install_headunit.ps1
#
# Everything it prints is also saved to install_log_<date>_<time>.txt.

$ErrorActionPreference = 'Continue'
$VERSION = '2 (Dec 15)'

$ROOT   = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$APKDIR = Join-Path $ROOT 'APKs'
$MODDIR = Join-Path $ROOT 'bluetooth_a2dp_avrcp_SINK'
$TMP    = '/data/local/tmp'

# ======================================================================== output
function Step($t) { Write-Host ""; Write-Host "==> $t" -ForegroundColor Cyan }
function Info($t) { Write-Host "    $t" }
function Good($t) { Write-Host "    OK    $t" -ForegroundColor Green }
function Bad($t)  { Write-Host "    FAIL  $t" -ForegroundColor Red }
function Warn($t) { Write-Host "    !     $t" -ForegroundColor Yellow }
function Ask([string]$q) { (Read-Host "    $q [y/N]") -match '^\s*[yY]' }

$script:results = New-Object System.Collections.ArrayList
function Result([string]$what, [bool]$ok, [string]$detail = '') {
    [void]$script:results.Add([pscustomobject]@{ What = $what; Ok = $ok; Detail = $detail })
    if ($ok) { Good "$what $detail" } else { Bad "$what $detail" }
}

# Stops the script with a message (caught below, so the summary and log still happen).
function Stop-Here([string]$msg) { throw "STOPHERE:$msg" }

# ======================================================================== adb
$script:adb = $null
$script:serial = $null

# Runs adb with a time limit. Returns @{ Code; Out; TimedOut }.
function Invoke-Adb {
    param([string[]]$AdbArgs, [int]$TimeoutSec = 30, [switch]$NoSerial)
    $all = @()
    if ($script:serial -and -not $NoSerial) { $all += @('-s', $script:serial) }
    $all += $AdbArgs
    $argLine = ($all | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:adb
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    try {
        $p = [System.Diagnostics.Process]::Start($psi)
    } catch {
        return @{ Code = -1; Out = "couldn't start adb: $($_.Exception.Message)"; TimedOut = $false }
    }
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        return @{ Code = -1; Out = (($so.Result + $se.Result).Trim()); TimedOut = $true }
    }
    $p.WaitForExit()
    return @{ Code = $p.ExitCode; Out = (($so.Result + "`n" + $se.Result).Trim()); TimedOut = $false }
}

function Sh([string]$cmd, [int]$TimeoutSec = 30) { Invoke-Adb @('shell', $cmd) -TimeoutSec $TimeoutSec }
function Su([string]$cmd, [int]$TimeoutSec = 30) { Invoke-Adb @('shell', "su -c '$cmd'") -TimeoutSec $TimeoutSec }

# Lists connected devices as objects with Serial and State.
function Get-Devices {
    $r = Invoke-Adb @('devices') -NoSerial -TimeoutSec 20
    $list = @()
    foreach ($line in ($r.Out -split "`r?`n")) {
        if ($line -match '^(\S+)\s+(device|unauthorized|offline|recovery|sideload|bootloader|no permissions.*|authorizing|connecting)\s*$') {
            $list += [pscustomobject]@{ Serial = $Matches[1]; State = $Matches[2] }
        }
    }
    return ,$list
}

# Makes sure the chosen tablet is still connected and ready; offers to retry.
function Assert-Device([string]$before) {
    while ($true) {
        $r = Invoke-Adb @('get-state') -TimeoutSec 10
        if ($r.Out.Trim() -eq 'device') { return }
        Warn "The tablet isn't connected or ready (state: '$($r.Out.Trim())') before: $before"
        Info "Check the cable, unlock the tablet, and accept any USB debugging prompt."
        if (-not (Ask "Retry?")) { Stop-Here "Tablet disconnected before: $before" }
        Invoke-Adb @('reconnect') -NoSerial -TimeoutSec 15 | Out-Null
        Start-Sleep -Seconds 3
    }
}

# Newest file in a folder whose name matches a regex, by the version numbers in the name.
function Get-Newest([string]$dir, [string]$regex) {
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $files = @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Name -match $regex })
    if ($files.Count -eq 0) { return $null }
    $files | Sort-Object -Property @{ Expression = {
        (([regex]::Matches($_.Name, '\d+')) | ForEach-Object { $_.Value.PadLeft(8, '0') }) -join '.'
    } } -Descending | Select-Object -First 1
}

# Turns an adb install failure into plain words.
function Explain-InstallError([string]$out) {
    $map = [ordered]@{
        'INSTALL_FAILED_UPDATE_INCOMPATIBLE' = "A copy signed by someone else is installed. Uninstall it on the tablet first (this deletes its settings), then run again."
        'INSTALL_FAILED_VERSION_DOWNGRADE'   = "A newer version is already installed."
        'INSTALL_FAILED_INSUFFICIENT_STORAGE'= "Not enough free space on the tablet."
        'INSTALL_FAILED_OLDER_SDK'           = "This app needs a newer Android version than the tablet has."
        'INSTALL_FAILED_NO_MATCHING_ABIS'    = "This APK isn't built for the tablet's processor."
        'INSTALL_FAILED_USER_RESTRICTED'     = "The tablet blocked installing over USB. Turn on 'Install via USB' in Developer options, or accept the prompt on the tablet."
        'INSTALL_FAILED_VERIFICATION_FAILURE'= "Play Protect or the tablet's app check blocked it. Check the tablet's screen."
        'INSTALL_PARSE_FAILED'               = "The APK file is damaged or incomplete. Download it again."
        'INSTALL_FAILED_INVALID_APK'         = "The APK file is damaged or incomplete. Download it again."
        'INSTALL_FAILED_ALREADY_EXISTS'      = "Already installed and couldn't be replaced."
    }
    foreach ($k in $map.Keys) { if ($out -match $k) { return "$($map[$k]) ($k)" } }
    $m = [regex]::Match($out, 'Failure \[([^\]]+)\]')
    if ($m.Success) { return $m.Groups[1].Value }
    return ($out -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
}

# ======================================================================== main
$logFile = Join-Path $ROOT ("install_log_{0}.txt" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
try { Start-Transcript -Path $logFile -ErrorAction Stop | Out-Null; $logging = $true } catch { $logging = $false }

$exitCode = 0
try {
    Write-Host "install_headunit.ps1 - version $VERSION" -ForegroundColor Green

    # -------------------------------------------------------------- 0. summary
    Write-Host ""
    Write-Host "  This sets up a rooted Android tablet as a car head unit. It will:" -ForegroundColor White
    Write-Host ""
    Write-Host "    1. Check adb, the tablet connection, root and the Android / Magisk versions."
    Write-Host "    2. Install the Bluetooth receiver Magisk module (bluetooth_a2dp_avrcp_SINK\)."
    Write-Host "    3. Install or update LiteDash and Open Headunit (newest APKs in APKs\)."
    Write-Host "    4. Ask about the optional apps found in APKs\: Shizuku, RootlessJamesDSP, Magisk."
    Write-Host "    5. Offer to reboot the tablet (the module needs it)."
    Write-Host "    6. List what's left to do by hand (Bluetooth versions, pairing, permissions)."
    Write-Host ""
    Write-Host "  Apps are updated in place and keep their settings. Nothing is uninstalled or wiped." -ForegroundColor DarkGray
    Write-Host "  Before starting: tablet plugged in, unlocked, USB debugging on, and" -ForegroundColor DarkGray
    Write-Host "  Shell allowed in Magisk > Superuser." -ForegroundColor DarkGray
    Write-Host ""
    if (-not (Ask "Continue?")) { Info "Cancelled, nothing changed."; Stop-Here '' }

    # -------------------------------------------------------------- 1. checks
    Step "Checking this PC"
    $haveApks = Test-Path -LiteralPath $APKDIR
    $haveMod  = Test-Path -LiteralPath $MODDIR
    if ($haveApks) { Good "APKs folder" } else { Warn "APKs folder not found next to this script: no apps will be installed." }
    if ($haveMod)  { Good "bluetooth_a2dp_avrcp_SINK folder" } else { Warn "bluetooth_a2dp_avrcp_SINK folder not found next to this script: the module will be skipped." }
    if (-not $haveApks -and -not $haveMod) { Stop-Here "Nothing to install. Keep this script in the same folder as APKs\ and bluetooth_a2dp_avrcp_SINK\." }

    foreach ($p in @((Join-Path $ROOT 'adb.exe'), (Join-Path (Get-Location) 'adb.exe'))) {
        if (Test-Path -LiteralPath $p) { $script:adb = $p; break }
    }
    if (-not $script:adb) {
        $cmd = Get-Command adb -ErrorAction SilentlyContinue
        if ($cmd) { $script:adb = $cmd.Source }
    }
    if (-not $script:adb) {
        Stop-Here ("adb not found. Install Google's SDK Platform-Tools " +
                   "(developer.android.com/tools/releases/platform-tools), then either add its folder to PATH " +
                   "or copy adb.exe, AdbWinApi.dll and AdbWinUsbApi.dll next to this script.")
    }
    $v = Invoke-Adb @('version') -NoSerial -TimeoutSec 15
    if ($v.Code -ne 0 -or $v.Out -notmatch 'Android Debug Bridge') {
        Stop-Here "adb was found at $($script:adb) but doesn't run: $($v.Out)"
    }
    $adbVer = ([regex]::Match($v.Out, 'version ([\d.]+)')).Groups[1].Value
    Good "adb $adbVer ($($script:adb))"

    $s = Invoke-Adb @('start-server') -NoSerial -TimeoutSec 30
    if ($s.Code -ne 0) {
        Stop-Here ("The adb server won't start: $($s.Out)`n    Another program may be using adb (Android Studio, phone tools). " +
                   "Close them, or run 'adb kill-server', and try again.")
    }

    # -------------------------------------------------------------- device
    Step "Checking the tablet"
    while ($true) {
        $devs = Get-Devices
        $ready = @($devs | Where-Object { $_.State -eq 'device' })
        $notReady = @($devs | Where-Object { $_.State -ne 'device' })

        foreach ($d in $notReady) {
            switch -Regex ($d.State) {
                '^unauthorized' { Warn "$($d.Serial): not authorized. Unlock the tablet and tap Allow on the USB debugging prompt (tick 'Always allow')." }
                '^offline'      { Warn "$($d.Serial): offline. Unplug and replug the cable, or toggle USB debugging off and on." }
                '^(recovery|sideload)' { Warn "$($d.Serial): in $($d.State) mode. Boot it into Android first." }
                '^no permissions' { Warn "$($d.Serial): no permission to access it (USB driver). Install the Google USB driver." }
                default         { Warn "$($d.Serial): $($d.State). Wait a few seconds." }
            }
        }

        if ($ready.Count -eq 1) { $script:serial = $ready[0].Serial; break }
        if ($ready.Count -gt 1) {
            Info "More than one device is connected:"
            for ($i = 0; $i -lt $ready.Count; $i++) {
                $script:serial = $ready[$i].Serial
                $mdl = (Sh 'getprop ro.product.model' 10).Out.Trim()
                Info ("  {0}. {1}  ({2})" -f ($i + 1), $ready[$i].Serial, $mdl)
            }
            $script:serial = $null
            $pick = Read-Host "    Number of the tablet to set up (Enter to cancel)"
            if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $ready.Count) {
                $script:serial = $ready[[int]$pick - 1].Serial; break
            }
            Stop-Here "No device chosen."
        }
        if ($devs.Count -eq 0) {
            Warn "No device found. Plug in the tablet, unlock it, and turn on USB debugging"
            Info "  (Settings > System > Developer options > USB debugging)."
            Info "  Still nothing? Try another cable or port, or install the Google USB driver."
        }
        if (-not (Ask "Check again?")) { Stop-Here "No usable device." }
        Invoke-Adb @('reconnect', 'offline') -NoSerial -TimeoutSec 15 | Out-Null
        Start-Sleep -Seconds 2
    }

    $model = (Sh 'getprop ro.product.model').Out.Trim()
    $rel   = (Sh 'getprop ro.build.version.release').Out.Trim()
    $sdkS  = (Sh 'getprop ro.build.version.sdk').Out.Trim()
    $sdk = 0; [void][int]::TryParse($sdkS, [ref]$sdk)
    if ($sdk -eq 0) { Stop-Here "Couldn't read the tablet's Android version. Is it fully booted and unlocked?" }
    Good "$model ($script:serial), Android $rel (SDK $sdk)"
    $abi = (Sh 'getprop ro.product.cpu.abi').Out.Trim()
    $free = (Sh "df -k /data | tail -1").Out
    $freeMb = 0
    $fm = [regex]::Match($free, '\s(\d+)\s+\d+%')
    if ($fm.Success) { $freeMb = [int]([long]$fm.Groups[1].Value / 1024) }
    if ($freeMb -gt 0) {
        if ($freeMb -lt 300) { Warn "Only $freeMb MB free on the tablet. Installs may fail." } else { Good "$freeMb MB free, CPU $abi" }
    }

    # -------------------------------------------------------------- root / magisk
    Step "Checking root and Magisk"
    $wantModule = $haveMod
    $hasRoot = $false
    $suWhich = (Sh 'command -v su' 10).Out.Trim()
    if (-not $suWhich) {
        Warn "No 'su' on the tablet: it isn't rooted (or Magisk isn't installed)."
        if ($wantModule) { Warn "The Bluetooth module needs Magisk root, so it will be skipped." }
        $wantModule = $false
    } else {
        Info "If Magisk asks on the tablet to allow Shell, tap Grant."
        Info "(Newer Magisk may not ask: allow Shell in Magisk > Superuser.)"
        while ($true) {
            $id = Su 'id' 25
            if ($id.Out -match 'uid=0') { $hasRoot = $true; break }
            if ($id.TimedOut) { Warn "No answer from root (a prompt may be waiting on the tablet)." }
            else { Warn "Root denied for Shell: $($id.Out)" }
            $r = Read-Host "    Allow Shell in Magisk > Superuser, then press Enter to retry (or type S to skip the module)"
            if ($r -match '^\s*[sS]') { break }
        }
        if ($hasRoot) {
            $mv = (Su 'magisk -V' 15).Out.Trim()
            $mvn = 0; [void][int]::TryParse(($mv -split "`n")[0].Trim(), [ref]$mvn)
            $mvs = (Su 'magisk -v' 15).Out.Trim()
            if ($mvn -eq 0) {
                Warn "Root works, but the 'magisk' command wasn't found. The module needs Magisk."
                $wantModule = $false
            } elseif ($mvn -lt 20400) {
                Warn "Magisk $mvs is too old to install modules (needs v20.4+). Update Magisk first."
                $wantModule = $false
            } else {
                Good "Root, Magisk $mvs"
                if ($mvn -lt 28000) { Warn "Magisk is older than v28: the module's Action button (switching modes) won't show." }
            }
        } else {
            $wantModule = $false
        }
    }
    if ($wantModule -and $sdk -lt 26) {
        Warn "Android $rel is older than 8: the Bluetooth module doesn't support it, skipping it."
        $wantModule = $false
    }

    # -------------------------------------------------------------- plan
    Step "Finding the files"
    $module = $null
    if ($wantModule) {
        $module = Get-Newest $MODDIR '^bt_a2dp_sink_v[\d.]+\.zip$'
        if ($module) { Good "Module: $($module.Name)" } else { Warn "No bt_a2dp_sink_v*.zip in bluetooth_a2dp_avrcp_SINK\: module skipped." }
    }

    $apps = @(
        [pscustomobject]@{ Name = 'LiteDash';         Regex = '^litedash-[\d.]+\.apk$';                         Optional = $false },
        [pscustomobject]@{ Name = 'Open Headunit';    Regex = '^com\.andrerinas\.headunitrevived_[\d.]+\.apk$'; Optional = $false },
        [pscustomobject]@{ Name = 'Shizuku';          Regex = '(?i)shizuku.*\.apk$';                            Optional = $true },
        [pscustomobject]@{ Name = 'RootlessJamesDSP'; Regex = '(?i)rootlessjamesdsp.*\.apk$';                   Optional = $true },
        [pscustomobject]@{ Name = 'Magisk app';       Regex = '^Magisk-v[\d.]+\.apk$';                          Optional = $true }
    )
    $todo = @()
    $missingRequired = @()
    if ($haveApks) {
        foreach ($a in $apps) {
            $f = Get-Newest $APKDIR $a.Regex
            if (-not $f) {
                if ($a.Optional) { Info "$($a.Name): not in APKs\, skipping" }
                else { Warn "$($a.Name): not found in APKs\"; $missingRequired += $a.Name }
                continue
            }
            if ($f.Length -lt 100KB) { Warn "$($a.Name): $($f.Name) is only $([int]($f.Length/1KB)) KB, probably a broken download. Skipping."; continue }
            if ($a.Optional) {
                if (-not (Ask "Install $($a.Name) ($($f.Name))?")) { continue }
            } else {
                Good "$($a.Name): $($f.Name)"
            }
            $todo += [pscustomobject]@{ Name = $a.Name; File = $f }
        }
    }
    if ($missingRequired.Count -gt 0) {
        Info "Run APKs\RUN-THIS_fetch_apks.bat to download: $($missingRequired -join ', ')"
        if (-not (Ask "Continue without them?")) { Stop-Here "Stopped: missing $($missingRequired -join ', ')." }
    }
    if (-not $module -and $todo.Count -eq 0) { Stop-Here "Nothing to install." }

    # -------------------------------------------------------------- module
    if ($module) {
        Step "Installing the Bluetooth module"
        Assert-Device 'installing the module'
        $remote = "$TMP/$($module.Name)"
        $push = Invoke-Adb @('push', $module.FullName, $remote) -TimeoutSec 120
        $size = (Sh "stat -c %s $remote" 10).Out.Trim()
        if ($push.Code -ne 0 -or $size -ne "$($module.Length)") {
            Result 'Module' $false "- copying it to the tablet failed: $($push.Out)"
        } else {
            $inst = Su "magisk --install-module $remote" 180
            Su "rm -f $remote" 10 | Out-Null
            $check = (Su 'ls /data/adb/modules_update/bt_a2dp_sink/module.prop /data/adb/modules/bt_a2dp_sink/module.prop' 10).Out
            if ($inst.TimedOut) {
                Result 'Module' $false "- Magisk didn't finish within 3 minutes. Install the zip from the Magisk app instead."
            } elseif ($check -match 'module\.prop' -and $inst.Out -notmatch '(?i)\b(error|abort|failed)\b') {
                Result 'Module' $true "$($module.Name) (starts after reboot)"
            } else {
                $last = ($inst.Out -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' | '
                Result 'Module' $false "- Magisk said: $last"
            }
        }
    }

    # -------------------------------------------------------------- apps
    if ($todo.Count -gt 0) { Step "Installing apps" }
    foreach ($t in $todo) {
        Assert-Device "installing $($t.Name)"
        Info "$($t.Name): $($t.File.Name) ..."
        $r = Invoke-Adb @('install', '-r', $t.File.FullName) -TimeoutSec 240
        if ($r.TimedOut) {
            Result $t.Name $false "- timed out. Check the tablet's screen for a prompt (Play Protect, 'Install via USB'), then run again."
        } elseif ($r.Out -match '(?m)^Success') {
            Result $t.Name $true
        } else {
            Result $t.Name $false ("- " + (Explain-InstallError $r.Out))
        }
    }

    # -------------------------------------------------------------- reboot
    if ($script:results | Where-Object { $_.What -eq 'Module' -and $_.Ok }) {
        Step "Reboot"
        Info "The module only starts after a reboot."
        if (Ask "Reboot the tablet now?") {
            $rb = Invoke-Adb @('reboot') -TimeoutSec 20
            if ($rb.Code -eq 0) { Info "Rebooting. Wait for it to finish booting before pairing." }
            else { Warn "Couldn't reboot it ($($rb.Out)). Reboot the tablet by hand." }
        } else {
            Warn "Reboot the tablet before pairing."
        }
    }
}
catch {
    $msg = "$($_.Exception.Message)"
    if ($msg.StartsWith('STOPHERE:')) {
        $msg = $msg.Substring(9)
        if ($msg) { Write-Host ""; Bad $msg }
        $exitCode = 1
    } else {
        Write-Host ""
        Bad "Unexpected error: $msg"
        Info "at line $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
        Info "Send the log file below if you need help."
        $exitCode = 2
    }
}
finally {
    # ---------------------------------------------------------------- summary
    if ($script:results.Count -gt 0) {
        Step "Summary"
        foreach ($r in $script:results) {
            if ($r.Ok) { Good $r.What } else { Bad "$($r.What) $($r.Detail)" }
        }
        if (@($script:results | Where-Object { -not $_.Ok }).Count -gt 0) { $exitCode = [Math]::Max($exitCode, 1) }

        Write-Host ""
        Write-Host "    Still to do by hand:" -ForegroundColor Yellow
        Write-Host "      1. Developer options on BOTH phone and tablet: Bluetooth AVRCP version 1.6"
        Write-Host "         (MAP version shouldn't matter; tested with 1.4)."
        Write-Host "      2. Forget the pairing on both devices, then pair again starting from the phone."
        Write-Host "      3. On the phone, open the tablet's paired device details and turn on every media"
        Write-Host "         option (Media audio, HD audio; names vary by Android version)."
        Write-Host "      4. Magisk > Superuser: allow root for each app that needs it (newer Magisk doesn't ask)."
        Write-Host "      5. Open LiteDash and Open Headunit and give them the permissions they ask for."
    }
    if ($logging) {
        try { Stop-Transcript | Out-Null } catch {}
        Write-Host ""
        Write-Host "    Log saved: $logFile" -ForegroundColor DarkGray
    }
    Write-Host ""
    Read-Host "Press Enter to exit"
}
exit $exitCode

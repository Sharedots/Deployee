param(
    [Parameter(Mandatory)][uri]$SiteUrl,
    [string]$Device = 'emulator-5554',
    [string]$Adb = 'adb',
    [switch]$ForceDeepIdle
)

$ErrorActionPreference = 'Stop'
$package = 'com.deployee.app'
$adbPath = (Get-Command $Adb -ErrorAction Stop).Source
if ($Device -notmatch '^emulator-\d+$') {
    throw 'This gesture and power-state test requires the stock Pixel Android emulator.'
}

function Invoke-Adb {
    $output = & $adbPath -s $Device @args
    if ($LASTEXITCODE -ne 0) { throw "ADB failed: $($args -join ' ')" }
    return $output
}
function Get-Revision {
    $headers = & curl.exe --silent --show-error --fail --head --max-time 12 -H 'X-Pinggy-No-Screen: 1' $SiteUrl.AbsoluteUri
    if ($LASTEXITCODE -ne 0) { throw 'The website failed its HTTP check.' }
    $value = [regex]::Match(($headers -join [Environment]::NewLine), '(?im)^x-deployee-revision:\s*([a-f0-9]{32})\s*$')
    if (!$value.Success) { throw 'The website response is missing the DePloyee revision.' }
    return $value.Groups[1].Value
}
function Assert-Hosting([string]$Phase) {
    if ((Get-Revision) -ne $revision) { throw "The site revision changed $Phase." }
    if ((Invoke-Adb shell pidof $package) -ne $processId) { throw "Android restarted the host $Phase." }
    $service = (Invoke-Adb shell dumpsys activity services $package) -join [Environment]::NewLine
    if ($service -notmatch 'isForeground=true') { throw "The hosting foreground service is missing $Phase." }
    Write-Output "Verified $Phase."
}
function Test-RecentTask {
    $tasks = (Invoke-Adb shell dumpsys activity recents) -join [Environment]::NewLine
    return $tasks -match 'Recent #[^\r\n]*com\.deployee\.app'
}

$revision = Get-Revision
$processId = Invoke-Adb shell pidof $package
$activity = (Invoke-Adb shell dumpsys activity activities) -join [Environment]::NewLine
if ($activity -notmatch 'topResumedActivity=.*com\.deployee\.app') {
    throw 'Open the active project in DePloyee before running this test.'
}
$size = @(Invoke-Adb shell wm size)[-1]
$dimensions = [regex]::Match($size, '(\d+)x(\d+)')
if (!$dimensions.Success) { throw 'Could not determine emulator display size.' }
$width = [int]$dimensions.Groups[1].Value
$height = [int]$dimensions.Groups[2].Value
$addedExemption = $false
$idleWasForced = $false

try {
    Assert-Hosting 'in the foreground'
    if (!(Test-RecentTask)) { throw 'DePloyee is missing from Recents before the swipe.' }
    Invoke-Adb shell input keyevent KEYCODE_SLEEP | Out-Null
    Start-Sleep -Seconds 2
    if (((Invoke-Adb shell dumpsys power) -join [Environment]::NewLine) -notmatch 'mWakefulness=Asleep') {
        throw 'The emulator did not go to sleep.'
    }
    Assert-Hosting 'with the screen asleep'
    Invoke-Adb shell input keyevent KEYCODE_WAKEUP | Out-Null
    Invoke-Adb shell wm dismiss-keyguard | Out-Null
    Invoke-Adb shell input keyevent KEYCODE_APP_SWITCH | Out-Null
    Start-Sleep -Seconds 1
    $center = [int]($width * .52)
    Invoke-Adb shell input swipe $center ([int]($height * .65)) $center ([int]($height * .10)) 350 | Out-Null
    Start-Sleep -Seconds 2
    if (Test-RecentTask) {
        throw 'The DePloyee card remains in Recents. Check the emulator launcher.'
    }
    Assert-Hosting 'after swiping away the app task'

    if ($ForceDeepIdle) {
        $priorExemption = (Invoke-Adb shell dumpsys deviceidle whitelist) -match '(^|,)com\.deployee\.app(,|$)'
        if (!$priorExemption) {
            Invoke-Adb shell dumpsys deviceidle whitelist "+$package" | Out-Null
            $addedExemption = $true
        }
        Invoke-Adb shell dumpsys battery unplug | Out-Null
        $idleWasForced = $true
        Invoke-Adb shell input keyevent KEYCODE_SLEEP | Out-Null
        Invoke-Adb shell dumpsys deviceidle force-idle | Out-Null
        if ((Invoke-Adb shell dumpsys deviceidle get deep) -notcontains 'IDLE') {
            throw 'The emulator did not enter deep Doze.'
        }
        Assert-Hosting 'in deep Doze with Android battery optimization disabled'
        Invoke-Adb shell dumpsys deviceidle unforce | Out-Null
    }

    Invoke-Adb shell input keyevent KEYCODE_WAKEUP | Out-Null
    Invoke-Adb shell wm dismiss-keyguard | Out-Null
    Invoke-Adb shell am start -W -n "$package/.MainActivity" | Out-Null
    Assert-Hosting 'after reopening DePloyee'
} finally {
    if ($idleWasForced) {
        Invoke-Adb shell dumpsys deviceidle unforce | Out-Null
        Invoke-Adb shell dumpsys battery reset | Out-Null
    }
    if ($addedExemption) {
        Invoke-Adb shell dumpsys deviceidle whitelist "-$package" | Out-Null
    }
    Invoke-Adb shell input keyevent KEYCODE_WAKEUP | Out-Null
}

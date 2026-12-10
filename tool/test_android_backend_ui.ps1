param(
    [Parameter(Mandatory)][string]$Device,
    [string]$Adb = 'adb'
)

$ErrorActionPreference = 'Stop'
$adbPath = (Get-Command $Adb -ErrorAction Stop).Source
$layoutPath = "/data/local/tmp/deployee-$([guid]::NewGuid().ToString('N')).xml"

function Invoke-Adb {
    $output = & $adbPath -s $Device @args
    if ($LASTEXITCODE -ne 0) { throw "ADB failed: $($args -join ' ')" }
    return $output
}

function Get-Layout {
    Invoke-Adb shell uiautomator dump $layoutPath | Out-Null
    [xml]$layout = (Invoke-Adb shell cat $layoutPath) -join "`n"
    return $layout
}

function Find-Control($Layout, [string]$Label) {
    $exact = $Layout.SelectSingleNode("//node[@package='com.deployee.app' and (@text='$Label' or @content-desc='$Label')]")
    if ($exact) { return $exact }
    return $Layout.SelectSingleNode("//node[@package='com.deployee.app' and " +
        "starts-with(normalize-space(@content-desc), '$Label ')]")
}

function Tap-Control($Layout, [string]$Label) {
    $node = Find-Control $Layout $Label
    if (!$node) { throw "DePloyee did not show '$Label'." }
    $bounds = [regex]::Match($node.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if (!$bounds.Success) { throw "Could not locate '$Label' on the screen." }
    $x = ([int]$bounds.Groups[1].Value + [int]$bounds.Groups[3].Value) / 2
    $y = ([int]$bounds.Groups[2].Value + [int]$bounds.Groups[4].Value) / 2
    Invoke-Adb shell input tap ([int]$x) ([int]$y) | Out-Null
}

try {
    Invoke-Adb shell am start -W -n com.deployee.app/.MainActivity | Out-Null
    $activity = (Invoke-Adb shell dumpsys activity activities) -join "`n"
    $window = (Invoke-Adb shell dumpsys window) -join "`n"
    if ($activity -notmatch 'topResumedActivity=.*com\.deployee\.app' -or
        $window -notmatch 'mCurrentFocus=.*com\.deployee\.app') {
        throw 'Unlock the phone and allow DePloyee to come to the foreground.'
    }

    $layout = Get-Layout
    if (!(Find-Control $layout 'Deploy') -and (Find-Control $layout 'Backend deployments')) {
        Tap-Control $layout 'Back'
        $layout = Get-Layout
    }
    Tap-Control $layout 'Deploy'
    $layout = Get-Layout
    Tap-Control $layout 'Backend deployments'
    $layout = Get-Layout
    if (!(Find-Control $layout 'This phone')) {
        throw 'Open runner setup on an unpaired install to exercise both connection modes.'
    }

    Tap-Control $layout 'Remote host'
    $layout = Get-Layout
    $entries = $layout.SelectNodes("//node[@package='com.deployee.app' and @class='android.widget.EditText']")
    if ($entries.Count -ne 2 -or (Find-Control $layout 'Set up on-device Docker')) {
        throw 'The remote address and pairing form did not replace the phone form.'
    }
    Tap-Control $layout 'This phone'
    $layout = Get-Layout
    if (!(Find-Control $layout 'Set up Docker on this phone')) { throw 'On-device Docker panel did not appear.' }

    $size = @(Invoke-Adb shell wm size)[-1]
    $display = [regex]::Match($size, '(\d+)x(\d+)')
    if (!$display.Success) { throw 'Could not read the Android display size.' }
    $x = [int]([int]$display.Groups[1].Value * 0.94)
    $height = [int]$display.Groups[2].Value
    Invoke-Adb shell input swipe $x ([int]($height * 0.7)) $x ([int]($height * 0.35)) 350 | Out-Null
    $layout = Get-Layout
    if (Find-Control $layout 'Manual runner pairing') {
        Tap-Control $layout 'Manual runner pairing'
        $layout = Get-Layout
        Invoke-Adb shell input swipe $x ([int]($height * 0.7)) $x ([int]($height * 0.35)) 350 | Out-Null
        $layout = Get-Layout
    }
    if (!(Find-Control $layout 'Connect runner')) { throw 'The connect control is inaccessible after the swipe.' }
    Invoke-Adb shell input keyevent KEYCODE_BACK | Out-Null
    $layout = Get-Layout
    if (!(Find-Control $layout 'Backend deployments')) { throw 'Android Back did not return to Deploy.' }

    Write-Output 'Verified USB taps, both runner modes, scrolling, and Android Back.'
} finally {
    Invoke-Adb shell rm -f $layoutPath | Out-Null
}

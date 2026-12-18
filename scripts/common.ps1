$ErrorActionPreference = "Stop"
$script:Adb = $env:DATINGPRO_ADB
$script:Device = $env:DATINGPRO_DEVICE
$script:DisplayVerified = $false
if (-not $script:Adb -or -not (Test-Path -LiteralPath $script:Adb -PathType Leaf)) { throw 'Set DATINGPRO_ADB to the full adb.exe path.' }
if (-not $script:Device -or $script:Device -notmatch '^[A-Za-z0-9._:-]+$') { throw 'Set DATINGPRO_DEVICE to the authorized device serial.' }
function Invoke-Adb {
    param([Parameter(ValueFromRemainingArguments=$true)][string[]]$AdbArgs)
    if (-not $script:DisplayVerified) {
        $size = (& $script:Adb -s $script:Device shell wm size) -join "`n"
        if ($LASTEXITCODE -ne 0) { throw 'Cannot verify device display.' }
        $effective = [regex]::Matches($size, '(?m)^(?:Physical|Override) size:\s*(\d+x\d+)\s*$')
        if ($effective.Count -eq 0 -or $effective[$effective.Count-1].Groups[1].Value -ne '1200x1920') { throw 'Unsupported display size. This release requires 1200x1920 portrait.' }
        $script:DisplayVerified = $true
    }
    & $script:Adb -s $script:Device @AdbArgs
    if ($LASTEXITCODE -ne 0) { throw "ADB command failed: $($AdbArgs -join ' ')" }
}
function Assert-HingeFocus {
    $focus = (Invoke-Adb shell dumpsys window) -join "`n"
    if ($focus -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/') { throw "NOT IN HINGE - stopping" }
}
function Get-UiNodes {
    Invoke-Adb shell rm -f /sdcard/ui.xml | Out-Null
    $dump = Invoke-Adb shell uiautomator dump /sdcard/ui.xml 2>&1
    if (($dump -join " ") -notmatch "dumped to") { throw "UI hierarchy dump failed: $($dump -join ' ')" }
    $xmlText = (Invoke-Adb shell cat /sdcard/ui.xml) -join "`n"
    if (-not $xmlText.Trim()) { throw "UI hierarchy is empty." }
    [xml]$xml = $xmlText
    $result = @()
    foreach ($n in $xml.SelectNodes("//node")) {
        $text = [System.Net.WebUtility]::HtmlDecode($n.GetAttribute("text"))
        $desc = [System.Net.WebUtility]::HtmlDecode($n.GetAttribute("content-desc"))
        $label = if ($text) { $text } else { $desc }
        $bounds = $n.GetAttribute("bounds")
        if ($label -or $bounds) {
            $result += [pscustomobject]@{
                Bounds=$bounds; Text=$text; Description=$desc; Label=$label
                Clickable=($n.GetAttribute("clickable") -eq "true")
                Class=$n.GetAttribute("class")
            }
        }
    }
    return $result
}
function Format-UiNodes {
    param([object[]]$Nodes)
    foreach ($n in $Nodes) {
        if ($n.Label) { "{0} | {1}" -f $n.Bounds,$n.Label }
    }
}
function Get-BoundsCenter {
    param([string]$Bounds)

    if ($Bounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
        throw "Unrecognized bounds: $Bounds"
    }

    $X1 = [int]$matches[1]
    $Y1 = [int]$matches[2]
    $X2 = [int]$matches[3]
    $Y2 = [int]$matches[4]

    $X = [int](($X1 + $X2) / 2)
    $Y = [int](($Y1 + $Y2) / 2)

    if ($X -lt 0 -or $X -gt 1199 -or $Y -lt 0 -or $Y -gt 1919) {
        throw "Calculated coordinates are outside the tablet screen: X=$X, Y=$Y"
    }

    return ,@($X, $Y)
}

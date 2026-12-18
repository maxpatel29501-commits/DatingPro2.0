. "$PSScriptRoot\common.ps1"
Assert-HingeFocus
for ($i=0; $i -lt 12; $i++) {
    Invoke-Adb shell input swipe 540 450 540 700 800 | Out-Null
    Start-Sleep -Milliseconds 150
}
"Returned toward top of profile."

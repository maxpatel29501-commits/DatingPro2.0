param(
    [Parameter(Mandatory=$true)][string]$ProfileName,
    [Parameter(Mandatory=$true)][string]$Anchor
)
. "$PSScriptRoot\common.ps1"
function Get-DiscoverSkip {
    $nodes = @(Get-UiNodes)
    $labels = @($nodes | ForEach-Object { if ($_.Label) { $_.Label.Trim() } })
    if ($labels -notcontains 'Discover' -or ($labels -join "\n") -match 'Too many people are waiting|Send priority like|Edit comment|Send a Rose|Verify your account|Payment required|Sign in to continue') {
        throw 'Unexpected screen or restriction. Check Hinge.'
    }
    $buttons = @($nodes | Where-Object { $_.Description -cmatch '^Skip .+' -and $_.Clickable })
    if ($buttons.Count -ne 1) { throw 'Cannot identify unique Skip button.' }
    $focus = (Invoke-Adb shell dumpsys window) -join [Environment]::NewLine
    if ($focus -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/') { throw 'Focus changed.' }
    return @{ Button=$buttons[0]; Labels=$labels }
}
$before = Get-DiscoverSkip
if ($before.Button.Description -cne "Skip $ProfileName") { throw 'Profile identity mismatch. No tap.' }
if ($before.Labels -cnotcontains $Anchor.Trim()) { throw 'Final-top scan anchor mismatch. No tap.' }
$xy = Get-BoundsCenter $before.Button.Bounds
Invoke-Adb shell input tap $xy[0] $xy[1] | Out-Null
Start-Sleep -Seconds 3
$after = Get-DiscoverSkip
if ($after.Button.Description -ceq $before.Button.Description -or $after.Labels -ccontains $Anchor.Trim()) { throw 'Advancement uncertain. Do not retry.' }
'SKIP CONFIRMED - PROFILE ADVANCED'

# Only invoked after a verified first send tap reports the known Rose offer error.
# No scrolling, retyping, reopening the composer, or repeated taps.
param([Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$ProfileName)
. "$PSScriptRoot\common.ps1"

function Get-OfferXml {
    $focus=(Invoke-Adb shell dumpsys window) -join [Environment]::NewLine
    if($focus -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/'){throw 'Hinge is not in focus. No fallback tap.'}
    $dump=Invoke-Adb shell uiautomator dump /sdcard/datingpro_rose_offer.xml
    if(($dump -join ' ') -notmatch 'dumped to'){throw 'Offer hierarchy unavailable. No fallback tap.'}
    [xml]$doc=(Invoke-Adb shell cat /sdcard/datingpro_rose_offer.xml) -join [Environment]::NewLine
    return $doc
}

function Get-OrdinaryLikeOffer([xml]$Doc,[string]$ExpectedName) {
    $nodes=@($Doc.SelectNodes('//node[@package="co.hinge.app"]'))
    $labels=@(foreach($node in $nodes){ $node.GetAttribute('text'); $node.GetAttribute('content-desc') })
    if(($labels -join ' ') -match "(?i)too many people are waiting|out of likes|no likes left|like limit|daily limit|payment required|purchase required|sign in to continue|verify your account"){
        throw 'Restriction detected. No fallback tap.'
    }
    $identities=@($nodes|ForEach-Object{$_.GetAttribute('content-desc')}|Where-Object{$_ -cmatch '^Skip .+'}|Select-Object -Unique)
    if($identities.Count -gt 1 -or ($identities.Count -eq 1 -and $identities[0] -cne "Skip $ExpectedName")){
        throw 'Profile changed or ambiguous. No fallback tap.'
    }
    # Only explicit alternative wording, never a generic Like button.
    $ordinary=@($nodes|Where-Object{
        $_.GetAttribute('enabled') -eq 'true' -and
        $_.GetAttribute('class') -eq 'android.widget.Button' -and
        ($_.GetAttribute('text') -match '^(Send (a )?Like (anyway|instead))$' -or
         $_.GetAttribute('content-desc') -match '^(Send (a )?Like (anyway|instead))$') -and
        $_.GetAttribute('text') -notmatch 'Rose' -and $_.GetAttribute('content-desc') -notmatch 'Rose'
    })
    $roses=@($nodes|Where-Object{
        $_.GetAttribute('enabled') -eq 'true' -and
        $_.GetAttribute('class') -eq 'android.widget.Button' -and
        ($_.GetAttribute('text') -match '^Send (a )?Rose( instead)?$' -or
         $_.GetAttribute('content-desc') -match '^Send (a )?Rose( instead)?$')
    })
    if($ordinary.Count -ne 1 -or $roses.Count -ne 1){throw 'Not a uniquely verified optional Rose offer with ordinary Like choice. No fallback tap.'}
    $bounds=$ordinary[0].GetAttribute('bounds')
    if($bounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$'){throw 'Invalid ordinary Like bounds. No fallback tap.'}
    $l=[int]$Matches[1];$t=[int]$Matches[2];$r=[int]$Matches[3];$b=[int]$Matches[4]
    if($l -ge $r -or $t -ge $b -or $r -gt 1200 -or $b -gt 1920){throw 'Ordinary Like outside tablet display. No fallback tap.'}
    $roseBounds=$roses[0].GetAttribute('bounds')
    if($roseBounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$'){throw 'Invalid Rose button bounds. No fallback tap.'}
    $rl=[int]$Matches[1];$rt=[int]$Matches[2];$rr=[int]$Matches[3];$rb=[int]$Matches[4]
    if($rl -ge $rr -or $rt -ge $rb -or $rr -gt 1200 -or $rb -gt 1920){throw 'Invalid Rose control geometry. No fallback tap.'}
    if($l -lt $rr -and $r -gt $rl -and $t -lt $rb -and $b -gt $rt){throw 'Like and Rose controls overlap. No fallback tap.'}
    # Reject overlap with actual bottom navigation, if exposed underneath the offer.
    foreach($nav in @($nodes|Where-Object{$_.GetAttribute('content-desc') -cin @('Discover','Standouts','Likes You','Matches','Profile Hub')})){
        if($nav.GetAttribute('bounds') -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$'){
            if($l -lt [int]$Matches[3] -and $r -gt [int]$Matches[1] -and $t -lt [int]$Matches[4] -and $b -gt [int]$Matches[2]){throw 'Normal Like overlaps navigation. No fallback tap.'}
        }
    }
    return [pscustomobject]@{Bounds=$bounds;RoseBounds=$roseBounds;X=[int](($l+$r)/2);Y=[int](($t+$b)/2)}
}

$first=Get-OrdinaryLikeOffer (Get-OfferXml) $ProfileName
$second=Get-OrdinaryLikeOffer (Get-OfferXml) $ProfileName
if($first.Bounds -cne $second.Bounds -or $first.RoseBounds -cne $second.RoseBounds){throw 'Offer controls moved. No fallback tap.'}
$focus=(Invoke-Adb shell dumpsys window) -join [Environment]::NewLine
if($focus -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/'){throw 'Hinge focus changed. No fallback tap.'}
Invoke-Adb shell input tap $second.X $second.Y | Out-Null
Start-Sleep -Seconds 3
$after=Get-OfferXml
$nodes=@($after.SelectNodes('//node[@package="co.hinge.app"]'))
$labels=@(foreach($node in $nodes){$node.GetAttribute('text');$node.GetAttribute('content-desc')})
if(($labels -join ' ') -match '(?i)Send (a )?Like (anyway|instead)|Send (a )?Rose|Send priority like|Too many people are waiting|out of likes|no likes left|like limit|daily limit|payment required|purchase required|verify your account|sign in to continue'){
    throw 'Fallback tapped once; unexpected confirmation or restriction remains. Do not repeat.'
}
$next=@($nodes|ForEach-Object{$_.GetAttribute('content-desc')}|Where-Object{$_ -cmatch '^Skip .+'}|Select-Object -Unique)
if($next.Count -ne 1 -or $next[0] -ceq "Skip $ProfileName" -or $labels -cnotcontains 'Discover'){
    throw 'Fallback tapped once; advancement unconfirmed. Do not repeat.'
}
Write-Host 'Optional Rose offer declined via ordinary Like choice.'
Write-Host 'SEND TAP COMPLETED; PROFILE ADVANCEMENT VERIFIED.'

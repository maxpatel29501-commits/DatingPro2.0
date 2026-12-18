# Read-only diagnostic: no taps, no typing, no sending, no scrolling.
param([switch]$SavedFailure, [string]$ProbeText = '')
. "$PSScriptRoot\common.ps1"
$focus=(Invoke-Adb shell dumpsys window) -join "`n"
if($focus -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/'){throw 'Hinge is not in focus.'}
if($SavedFailure){
    $raw=(Invoke-Adb shell cat /sdcard/datingpro_like_ui.xml) -join "`n"
}else{
    $dump=Invoke-Adb shell uiautomator dump /sdcard/datingpro_draft_diagnostic.xml
    if(($dump -join ' ') -notmatch 'dumped to'){throw 'UI dump failed.'}
    $raw=(Invoke-Adb shell cat /sdcard/datingpro_draft_diagnostic.xml) -join "`n"
}
[xml]$doc=$raw
if($ProbeText){
    $matches=@($doc.SelectNodes('//node') | Where-Object { $_.GetAttribute('text') -ceq $ProbeText -or $_.GetAttribute('content-desc') -ceq $ProbeText })
    $packages=@($doc.SelectNodes('//node') | ForEach-Object {$_.GetAttribute('package')} | Where-Object {$_} | Sort-Object -Unique)
    $editors=@($doc.SelectNodes('//node[@class="android.widget.EditText" or @focused="true"]') | ForEach-Object { [pscustomobject]@{Package=$_.GetAttribute('package');Class=$_.GetAttribute('class');Focused=$_.GetAttribute('focused');HasText=[bool]$_.GetAttribute('text')} })
    $probe = [pscustomobject]@{ExactMatches=@($matches | ForEach-Object { [pscustomobject]@{Package=$_.GetAttribute('package');Class=$_.GetAttribute('class');Bounds=$_.GetAttribute('bounds');Field=if($_.GetAttribute('text') -ceq $ProbeText){'text'}else{'content-desc'}} });Packages=$packages;EditorNodes=$editors}
    $probe | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path (Split-Path $PSScriptRoot -Parent) 'draft-probe.json') -Encoding UTF8
    Write-Host "Exact text matches across all packages: $($matches.Count)"
}
$rows=@(foreach($node in $doc.SelectNodes('//node[@package="co.hinge.app"]')){
    $text=$node.GetAttribute('text')
    $desc=$node.GetAttribute('content-desc')
    $class=$node.GetAttribute('class')
    if($text -or $desc -or $node.GetAttribute('focused') -eq 'true' -or $class -eq 'android.widget.EditText'){
        [pscustomobject]@{
            Class=$class; Text=$text; Description=$desc; ResourceId=$node.GetAttribute('resource-id')
            Focused=$node.GetAttribute('focused'); Focusable=$node.GetAttribute('focusable')
            Enabled=$node.GetAttribute('enabled'); Clickable=$node.GetAttribute('clickable')
            Bounds=$node.GetAttribute('bounds'); ParentClass=$node.ParentNode.GetAttribute('class')
        }
    }
})
if(-not ($rows | Where-Object { $_.Text -like '*Send priority like*' -or $_.Description -like '*Send priority like*' })){
    throw 'No Priority Like composer in this hierarchy. No editor diagnostic saved.'
}
$out=Join-Path (Split-Path $PSScriptRoot -Parent) 'draft-diagnostic.json'
$rows | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $out -Encoding UTF8
Write-Host "Diagnostic saved: $out. No action performed."

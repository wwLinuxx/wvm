# WebGL 2 in the browsers of the VM with the graphics card, and in Chrome with WARP as well: webgl.html draws, webgl.py compares.
# The browsers refuse WebGL 2 on the graphics card of VMware by lists of their own, so the test tells them to ignore those.
$ErrorActionPreference='SilentlyContinue'; $u='http://10.0.2.100:8099/webgl.html'; $p="$env:TEMP\wvm-web"; Get-Process firefox,chrome,msedge|Stop-Process -Force; Start-Sleep 1; Remove-Item $p -Recurse -Force
$c=(Get-Item 'C:\Program Files*\Google\Chrome\Application\chrome.exe'|select -First 1).FullName; $f=(Get-Item 'C:\Program Files*\Mozilla Firefox\firefox.exe'|select -First 1).FullName; $e=(Get-Item 'C:\Program Files*\Microsoft\Edge\Application\msedge.exe'|select -First 1).FullName
$n=0; foreach($r in @('warp','d3d11-warp',$c),@('chrome','d3d11',$c),@('edge','d3d11',$e)){ if($r[2]){ $n++; Start-Process $r[2] "--user-data-dir=`"$p\$($r[0])`" --no-first-run --no-default-browser-check --ignore-gpu-blocklist --use-angle=$($r[1]) --window-size=1300,900 $u#$($r[0])"; Start-Sleep 15; Get-Process chrome,msedge|Stop-Process -Force } }
if($f){ $n++; New-Item "$p\ff" -ItemType Directory -Force|Out-Null; 'user_pref("webgl.force-enabled",true);'|Set-Content "$p\ff\user.js"; Start-Process $f "-no-remote -profile `"$p\ff`" $u#firefox"; Start-Sleep 25; Get-Process firefox|Stop-Process -Force }
Send "browsers done: $n"

# Many short programs at once, as when Claude Code, git and builds work side by side, for the number of minutes in WVM_TEST_ARGS (5). Each start and end makes and
# frees an address space and kernel stacks. A second number there is gigabytes that other programs fill meanwhile: with little memory left, Windows moves pages and
# stacks out to its page file and back to other places. Reports wrong answers, programs that took more than 30 seconds, and crashed programs. Needs Git for Windows.
# Give "run" enough seconds: tools/test-vm.sh run tools/test-vm/churn.ps1 400
$ErrorActionPreference='SilentlyContinue'; $given=@("$WvmArgs".Trim() -split '\s+'); $minutes=[double]$given[0]; if(!$minutes){$minutes=5}; $fill=[int]$given[1]
$W="$env:TEMP\churn"; Remove-Item $W -Recurse -Force; New-Item $W -ItemType Directory|Out-Null; Set-Location $W
$begin=Get-Date; $until=$begin.AddMinutes($minutes); $git=(Get-Command git).Source; if(!$git){$git='C:\Program Files\Git\cmd\git.exe'}
$bash=(Resolve-Path "$(Split-Path $git)\..\bin\bash.exe").Path
& $git init -q repo; Set-Location repo; & $git config user.name t; & $git config user.email t@t; 1..200|%{Set-Content "f$_.txt" "file $_"}; & $git add -A; & $git commit -qm one; $head=(& $git rev-parse HEAD); Set-Location ..
$job=@'
$n=0; $slow=0; $bad=0; $sw=New-Object Diagnostics.Stopwatch
while((Get-Date) -lt [datetime]::FromFileTime(UNTIL)){ $n++; $sw.Restart()
  if((& 'GIT' -C repo rev-parse HEAD) -ne 'HEAD_'){$bad++}
  if((& 'GIT' -C repo status --porcelain)){$bad++}
  if((& 'BASH' -c 'for i in 1 2 3; do echo $i | cat | tr 1 1; done | wc -l') -ne 3){$bad++}
  if((cmd /c "echo $n| findstr $n") -ne "$n"){$bad++}
  if($sw.Elapsed.TotalSeconds -gt 30){$slow++}; Set-Content "$PID.now" "$n $bad $slow" }
'@.Replace('UNTIL',$until.ToFileTime()).Replace('GIT',$git).Replace('BASH',$bash).Replace('HEAD_',$head); Set-Content job.ps1 $job
$ps=@(1..10|%{Start-Process powershell '-ep bypass -File job.ps1' -PassThru -WindowStyle Hidden})
$hog='$b=@(1..4|%{New-Object byte[] 268435456}); while((Get-Date) -lt [datetime]::FromFileTime(UNTIL)){foreach($x in $b){[Array]::Clear($x,0,$x.Length); Start-Sleep -Milliseconds 300}}'.Replace('UNTIL',$until.ToFileTime()); Set-Content hog.ps1 $hog
if($fill){1..$fill|%{Start-Process powershell '-ep bypass -File hog.ps1' -WindowStyle Hidden}}
while((Get-Date) -lt $until){Start-Sleep 5}; $late=0; $ps|%{if(!$_.WaitForExit(60000)){$late++}}
$n=0;$bad=0;$slow=0; Get-Content *.now|%{$x=$_ -split ' '; $n+=[int]$x[0]; $bad+=[int]$x[1]; $slow+=[int]$x[2]}
$crash=@(Get-WinEvent -FilterHashtable @{LogName='Application';ProviderName='Application Error','Windows Error Reporting';StartTime=$begin}|?{$_.Id -eq 1000}).Count
Set-Location $env:TEMP; Remove-Item $W -Recurse -Force
Send "minutes $minutes, filled $fill GB, rounds $n, wrong answers $bad, slow rounds $slow, loops that did not end $late, crashed programs $crash"

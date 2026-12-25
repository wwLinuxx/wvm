# Everything at once, for the number of minutes in WVM_TEST_ARGS (5): one loop per CPU compiles and runs C++, programs start and end, files are copied
# and compared, and large blocks of memory come and go. Reports wrong results, crashed programs and whether Windows is still the one that was started.
# Give "run" enough seconds: tools/test-vm.sh run tools/test-vm/stress.ps1 400
$ErrorActionPreference='SilentlyContinue'; $minutes=[double]("$WvmArgs".Trim()); if(!$minutes){$minutes=5}
$W="$env:TEMP\stress"; Remove-Item $W -Recurse -Force; New-Item $W -ItemType Directory|Out-Null; Set-Location $W
$boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime; $begin=Get-Date; $until=$begin.AddMinutes($minutes)
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
'#include <map>
#include <regex>
#include <string>
#include <vector>
#include <algorithm>
#include <functional>
#include <iostream>
int main(){ std::map<std::string,std::vector<int>> m; for(int i=0;i<20000;i++) m[std::to_string(i%997)].push_back(i*31%1009); long s=0; for(auto&p:m){ std::sort(p.second.begin(),p.second.end(),std::greater<int>()); s+=p.second[0]*(long)p.first.size(); } std::regex r("([0-9]+)-([a-z]+)"); std::smatch q; std::string t="123-abc"; std::regex_match(t,q,r); std::cout<<s<<q[2]; }'|Set-Content a.cpp -Encoding ascii
"@call `"$vc`" >nul`r`n@for /L %%i in (1,1,100000) do @(cl /nologo /std:c++20 /O2 /EHsc /MP1 a.cpp /Fo%1.obj /Fe%1.exe /link /DEBUG >%1.log 2>&1 && %1.exe >>%1.ok || echo FAIL >>%1.bad) & echo.>>%1.ok"|Set-Content b.cmd -Encoding ascii
$n=[int]$env:NUMBER_OF_PROCESSORS; $ps=@(1..$n|%{Start-Process cmd "/c b.cmd j$_" -PassThru -WindowStyle Hidden})
$job=@'
$b=New-Object byte[] (48MB); (New-Object Random 7).NextBytes($b); $sha=[Security.Cryptography.SHA256]::Create(); $h=[BitConverter]::ToString($sha.ComputeHash($b)); $i=0
while((Get-Date) -lt [datetime]::FromFileTime(UNTIL)){ $i++; [IO.File]::WriteAllBytes("$PWD\mem$PID.bin",$b); Copy-Item "mem$PID.bin" "copy$PID.bin"
  $c=[IO.File]::ReadAllBytes("$PWD\copy$PID.bin"); if([BitConverter]::ToString($sha.ComputeHash($c)) -ne $h){Add-Content files.bad $i}; $c=$null; [GC]::Collect(); if((cmd /c echo $i) -ne "$i"){Add-Content files.bad "cmd $i"} }
Add-Content files.ok $i
'@.Replace('UNTIL',$until.ToFileTime()); Set-Content files.ps1 $job
$fs=@(1..2|%{Start-Process powershell '-ep bypass -File files.ps1' -PassThru -WindowStyle Hidden})
while((Get-Date) -lt $until){Start-Sleep 5}; $fs|%{$_.WaitForExit(60000)}|Out-Null; $ps|%{taskkill /f /t /pid $_.Id 2>$null}|Out-Null
$good=@(Get-Content *.ok|?{$_.Trim() -eq '2829965abc'}).Count; $wrong=@(Get-Content j*.ok|?{$_.Trim() -and $_.Trim() -ne '2829965abc'}).Count; $bad=@(Get-Content *.bad).Count
$crash=@(Get-WinEvent -FilterHashtable @{LogName='Application';ProviderName='Application Error','Windows Error Reporting';StartTime=$begin}|?{$_.Id -eq 1000}).Count
$same=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime -eq $boot; $files=(Get-Content files.ok|Measure-Object -Sum).Sum
Set-Location $env:TEMP; Remove-Item $W -Recurse -Force
Send "cpus $n, minutes $minutes, builds $good, wrong answers $wrong, failed $bad, files copied $files, crashed programs $crash, same Windows $same"

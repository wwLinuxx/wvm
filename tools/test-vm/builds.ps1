# Parallel MSVC builds: one loop per CPU compiles, links and runs a template-heavy C++ program for 60 seconds.
# Reports how many finished with the right answer. Needs Visual Studio with C++ in the VM.
$ErrorActionPreference='SilentlyContinue'; $W="$env:TEMP\cct"; Remove-Item $W -Recurse -Force; New-Item $W -ItemType Directory|Out-Null; Set-Location $W
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
'#include <map>
#include <regex>
#include <string>
#include <vector>
#include <algorithm>
#include <iostream>
#include <functional>
int main(){ std::map<std::string,std::vector<int>> m; for(int i=0;i<20000;i++) m[std::to_string(i%997)].push_back(i*31%1009); long s=0; for(auto&p:m){ std::sort(p.second.begin(),p.second.end(),std::greater<int>()); s+=p.second[0]*(long)p.first.size(); } std::regex r("([0-9]+)-([a-z]+)"); std::smatch q; std::string t="123-abc"; std::regex_match(t,q,r); std::cout<<s<<q[2]; }'|Set-Content a.cpp -Encoding ascii
"@call `"$vc`" >nul`r`n@for /L %%i in (1,1,%2) do @(cl /nologo /std:c++20 /O2 /EHsc /MP1 a.cpp /Fo%1.obj /Fe%1.exe /link /DEBUG >%1.log 2>&1 && %1.exe >>%1.ok || echo FAIL >>%1.bad) & echo.>>%1.ok"|Set-Content b.cmd -Encoding ascii
$n=[int]$env:NUMBER_OF_PROCESSORS; $r="cpus $n"
$t=[Diagnostics.Stopwatch]::StartNew(); $ps=1..$n|%{Start-Process cmd "/c b.cmd j$_ 200" -PassThru -WindowStyle Hidden}; Start-Sleep 60; $ps|%{taskkill /f /t /pid $_.Id 2>$null}|Out-Null; $s=$t.Elapsed.TotalSeconds
$good=@(Get-Content *.ok|?{$_.Trim() -eq '2829965abc'}).Count; $r+=" builds in 60s: $good"
Set-Location $env:TEMP; Remove-Item $W -Recurse -Force
Send $r

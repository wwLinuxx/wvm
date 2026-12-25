# Draws cards with a name through Direct2D on the GPU and on the CPU and compares the names: "wrong names 0".
# Needs Visual Studio with C++ in the VM.
$ErrorActionPreference='SilentlyContinue'; $W="$env:TEMP\wvm-card"; New-Item $W -ItemType Directory -Force|Out-Null; Set-Location $W
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
Remove-Item card.exe,*.bmp; Invoke-WebRequest -UseBasicParsing 'http://10.0.2.100:8099/card.cpp' -OutFile card.cpp
"@call `"$vc`" >nul`r`n@cl /nologo /O2 /EHsc /std:c++17 card.cpp"|Set-Content b.cmd -Encoding ascii
$b=@(cmd /c b.cmd 2>&1|?{$_ -match 'error'}); if(Test-Path card.exe){$b+=(& .\card.exe|Out-String)}else{$b+='FAILED: not built'}
foreach($n in 'gpu','cpu'){ if(Test-Path "$n.bmp"){ Invoke-WebRequest -UseBasicParsing -Method Post -Uri "http://10.0.2.100:8099/picture-$n" -InFile "$n.bmp" -ContentType 'application/octet-stream'|Out-Null } }
Send ($b -join "`n")

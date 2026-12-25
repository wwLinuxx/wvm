# Presents and draws in turns for six seconds and counts wrong pictures: "pictures 2033 wrong 0". Before the fix of 24 December
# nine of ten were wrong, and the top right quarter of the desktop flickered. Needs Visual Studio with C++ in the VM.
$ErrorActionPreference='SilentlyContinue'; $W="$env:TEMP\wvm-present"; New-Item $W -ItemType Directory -Force|Out-Null; Set-Location $W
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
Remove-Item present.exe; Invoke-WebRequest -UseBasicParsing 'http://10.0.2.100:8099/present.cpp' -OutFile present.cpp
"@call `"$vc`" >nul`r`n@cl /nologo /O2 /EHsc /std:c++17 present.cpp /link d3d11.lib dxgi.lib d3dcompiler.lib user32.lib"|Set-Content b.cmd -Encoding ascii
$b=@(cmd /c b.cmd 2>&1|?{$_ -match 'error'}); if(Test-Path present.exe){$b+=(& .\present.exe 6|Out-String)}else{$b+='FAILED: not built'}
Send ($b -join "`n")

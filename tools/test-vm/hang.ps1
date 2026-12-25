# Makes the real GPU of the Mac hang with an endless shader and looks whether the VM goes on: the last line must be "after: wrong 0".
# Only while no other VM runs and nobody works on the Mac: every program that draws at that moment can lose work.
# WVM_TEST_ARGS="1" only checks that the program itself works, "4000000000 compute" makes a compute shader hang: macOS never stops that
# one, and the picture of the VM stands still until the VM is ended (tools/test-vm.sh stop). Needs Visual Studio with C++ in the VM.
$ErrorActionPreference='SilentlyContinue'; $W="$env:TEMP\wvm-hang"; New-Item $W -ItemType Directory -Force|Out-Null; Set-Location $W
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
Remove-Item hang.exe; Invoke-WebRequest -UseBasicParsing 'http://10.0.2.100:8099/hang.cpp' -OutFile hang.cpp
"@call `"$vc`" >nul`r`n@cl /nologo /O2 /EHsc /std:c++17 hang.cpp /link d3d11.lib d3dcompiler.lib"|Set-Content b.cmd -Encoding ascii
$b=@(cmd /c b.cmd 2>&1|?{$_ -match 'error'}); $n=if("$WvmArgs"){"$WvmArgs"}else{'4000000000'}
if(Test-Path hang.exe){
  $p=Start-Process .\hang.exe $n -PassThru -NoNewWindow -RedirectStandardOutput out.txt
  if(!$p.WaitForExit(120000)){ $b+='FAILED: hangs'; $p.Kill() }; $b+=(Get-Content out.txt -Raw)
}else{$b+='FAILED: not built'}
Send ($b -join "`n")

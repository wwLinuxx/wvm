# Speed of 3D: builds gpu.cpp in the copy and draws each load for three seconds: many small draws, state changes, uploads, heavy
# pixel shaders, compute, reading back, a frame like that of a game. "9-" is Direct3D 9; "flip-" presents as browsers and newer
# games do, "full-" on the full screen, the others in a window the old way. Needs Visual Studio with C++ in the VM.
# For each: frames per second, the slowest 1 % of the frames, the time of the first ten frames, CPU time of the program per frame
# and a hash of a picture. Two builds that draw the same have the same hashes.
# WVM_TEST_ARGS="scene full-9-draws" runs only these, "caps" lists what the driver offers, "warp-scene" draws on the CPU, for
# comparing the picture; with "pictures" in it the pictures come to .build/test-vm/results, with "busy" all CPUs but two compute
# meanwhile.
$ErrorActionPreference='SilentlyContinue'; $W="$env:TEMP\wvm-gpu"; New-Item $W -ItemType Directory -Force|Out-Null; Set-Location $W; $at='http://10.0.2.100:8099'
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
Remove-Item gpu.exe; Invoke-WebRequest -UseBasicParsing "$at/gpu.cpp" -OutFile gpu.cpp
"@call `"$vc`" >nul`r`n@cl /nologo /O2 /EHsc /std:c++17 gpu.cpp /link d3d11.lib d3d9.lib dxgi.lib d3dcompiler.lib dxguid.lib user32.lib"|Set-Content b.cmd -Encoding ascii
$out=@(cmd /c b.cmd 2>&1|?{$_ -match 'error'})
$loads=@($WvmArgs -split ' '|?{$_ -and $_ -notin 'pictures','busy'}); if(!$loads){$loads='draws','plain','states','vertices','textures','pixels','blend','msaa','scene','flip-draws','flip-pixels','flip-scene','full-draws','full-9-draws','compute','readback','9-draws','9-fixed','9-vertices','9-textures','9-pixels','9-float','9-readback'}
if(Test-Path gpu.exe){foreach($l in $loads){Remove-Item p.bmp
  if($WvmArgs -match 'busy'){1..([Environment]::ProcessorCount-2)|%{Start-Process .\gpu.exe 'busy 5' -WindowStyle Hidden}}
  $r=@(& .\gpu.exe $l 3 p.bmp); $out+=if($r){$r}else{"$l FAILED: exit code $LASTEXITCODE"}; if("$r" -match '^FAILED'){$out[-1]="$l $r"}
  if($WvmArgs -match 'pictures' -and (Test-Path p.bmp)){Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$at/picture-$l" -InFile p.bmp|Out-Null}}}
Send ($out -join "`n")

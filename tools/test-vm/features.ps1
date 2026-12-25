# Does every kind of Direct3D 11 and Direct2D work on the graphics card of the VM and with WARP, the CPU renderer of Windows, and
# compares the results. Lines with WRONG, FAILED, MISSING or REMOVED are differences; the last line is the sum.
# WVM_TEST_ARGS="msaa" runs only the kinds with that word in the name. "msaa 50" does each of them 50 times on both sides and
# names those that do not give the same each time (UNSTEADY); "e 5" takes nearly all. Needs Visual Studio with C++ in the VM.
$ErrorActionPreference='SilentlyContinue'; $W="$env:TEMP\wvm-features"; New-Item $W -ItemType Directory -Force|Out-Null; Set-Location $W
$vc=(Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat'|select -First 1).FullName
Remove-Item features.exe; Invoke-WebRequest -UseBasicParsing 'http://10.0.2.100:8099/features.cpp' -OutFile features.cpp
"@call `"$vc`" >nul`r`n@cl /nologo /O1 /EHsc /std:c++17 features.cpp /link d3d11.lib dxgi.lib d3dcompiler.lib dxguid.lib d2d1.lib dwrite.lib user32.lib ole32.lib"|Set-Content b.cmd -Encoding ascii
$b=@(cmd /c b.cmd 2>&1|?{$_ -match 'error'}); if(Test-Path features.exe){
  $a=@{}; if("$WvmArgs"){$a.ArgumentList=if("$WvmArgs" -match '^(.*) (\d+)$'){"`"$($Matches[1])`" $($Matches[2])"}else{"`"$WvmArgs`""}}; $t=Get-Date
  $p=Start-Process .\features.exe @a -PassThru -NoNewWindow -RedirectStandardOutput out.txt -RedirectStandardError now.txt
  if(!$p.WaitForExit(75000)){ $b+="FAILED: hangs in '$(Get-Content now.txt -Tail 1)'"; $p.Kill() }
  $b+=(Get-Content out.txt -Raw)+"$([int]((Get-Date)-$t).TotalSeconds) s"
  if("$WvmArgs" -eq 'save'){ (New-Object Net.WebClient).UploadData("http://10.0.2.100:8099/reference",[IO.File]::ReadAllBytes("$W\features.dat"))|Out-Null }
}else{$b+='FAILED: not built'}
Send ($b -join "`n")

# After crash-write.ps1 and a hard switch-off: everything that was reported as written must be there and right.
$ErrorActionPreference = 'Stop'
try {
  $dir = 'C:\wvm-crash'; $sha = [Security.Cryptography.SHA256]::Create(); $good = 0; $bad = @()
  foreach ($line in Get-Content "$dir\done.txt" | ? { $_ -match '^\d+ [0-9A-F-]{95}$' }) {
    $n, $sum = $line -split ' '; $is = try { [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes("$dir\$n.bin"))) } catch { "$_" }
    if ($is -eq $sum) { $good++ } else { $bad += "$n" }
  }
  Send ("files that were written: $good good, $($bad.Count) bad $bad; chkdsk C: " + (Repair-Volume -DriveLetter C -Scan))
  Remove-Item $dir -Recurse -Force
} catch { Send "FAILED: $_" }

# Writes files without a pause, for a test that switches the VM off in the middle: file, flush, then its checksum in done.txt, flush.
# Start it, kill QEMU after some seconds, start the VM again and run crash-check.ps1.
$ErrorActionPreference = 'Stop'
$dir = 'C:\wvm-crash'; Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue; New-Item $dir -ItemType Directory | Out-Null
$sha = [Security.Cryptography.SHA256]::Create(); $list = [IO.FileStream]::new("$dir\done.txt", [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::Read, 4096, [IO.FileOptions]::WriteThrough)
Send 'writing'
$end = (Get-Date).AddSeconds(90); $data = New-Object byte[] 24MB
for ($i = 0; (Get-Date) -lt $end; $i++) {
  (New-Object Random $i).NextBytes($data)
  $f = [IO.FileStream]::new("$dir\$i.bin", [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None, 1MB, [IO.FileOptions]::WriteThrough); $f.Write($data, 0, $data.Length); $f.Flush($true); $f.Close()
  $line = [Text.Encoding]::ASCII.GetBytes("$i " + [BitConverter]::ToString($sha.ComputeHash($data)) + "`r`n"); $list.Write($line, 0, $line.Length); $list.Flush($true)
}

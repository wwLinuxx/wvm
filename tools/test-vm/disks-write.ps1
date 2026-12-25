# Partitions and formats every empty disk except the first, writes 300 MB of random data to each, measures the speed of
# the first disk and of the others, and keeps the checksums in C:\wvm-disks.txt for disks-check.ps1.
$ErrorActionPreference = 'Stop'
try {
  $o = @(); $sums = @()
  $data = New-Object byte[] 4MB; (New-Object Random 7).NextBytes($data)
  function Speed($path) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    $f = [IO.FileStream]::new($path, [IO.FileMode]::Create, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 4MB, [IO.FileOptions]::WriteThrough)
    for ($i = 0; $i -lt 75; $i++) { $data[0] = $i; $f.Write($data, 0, $data.Length) }
    $f.Flush($true); $f.Close(); $write = 300 / $w.Elapsed.TotalSeconds
    # 0x20000000 = FILE_FLAG_NO_BUFFERING: from the disk, not from the memory of Windows
    $w.Restart(); $f = [IO.FileStream]::new($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None, 4096, [IO.FileOptions]0x20000000)
    $b = New-Object byte[] 4MB; while ($f.Read($b, 0, $b.Length) -gt 0) {}; $f.Close()
    "write {0:N0} MB/s, read {1:N0} MB/s" -f $write, (300 / $w.Elapsed.TotalSeconds)
  }
  $o += "disk 0 (first): " + (Speed "$env:TEMP\wvm-speed.bin"); Remove-Item "$env:TEMP\wvm-speed.bin"
  foreach ($d in Get-Disk | ? { $_.Number -gt 0 -and $_.PartitionStyle -eq 'RAW' } | sort Number) {
    Initialize-Disk -Number $d.Number -PartitionStyle GPT
    $p = New-Partition -DiskNumber $d.Number -UseMaximumSize -AssignDriveLetter
    Format-Volume -Partition $p -FileSystem NTFS -NewFileSystemLabel "WVM$($d.Number)" -Confirm:$false | Out-Null
    $root = "$($p.DriveLetter):\"
    $o += "disk $($d.Number) as $root " + ('{0:N2} GB ' -f ((Get-Volume -DriveLetter $p.DriveLetter).Size / 1GB)) + (Speed "${root}data.bin")
    $sums += "WVM$($d.Number) " + (Get-FileHash "${root}data.bin" -Algorithm SHA256).Hash
  }
  if ($sums) { $sums | Set-Content C:\wvm-disks.txt }
  Send (($o + $sums) -join "`n")
} catch { Send ("FAILED: $_ $($_.InvocationInfo.PositionMessage)`n" + ($o -join "`n")) }

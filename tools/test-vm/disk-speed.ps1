# The speed of each disk that has a drive letter: 1 GB in a row, then 4 KB at random places, written through to the disk and read
# without the memory of Windows. Compare disks in the same run, or runs right after each other.
$ErrorActionPreference = 'Stop'
try {
  $noBuffer = [IO.FileOptions]0x20000000
  $o = foreach ($p in Get-Partition | ? DriveLetter | sort DiskNumber) {
    $file = "$($p.DriveLetter):\wvm-speed.bin"; $data = New-Object byte[] 4MB; $rnd = New-Object Random 5; $rnd.NextBytes($data); $text = "disk $($p.DiskNumber) $($p.DriveLetter):"
    foreach ($round in 1, 2) {
      $f = [IO.FileStream]::new($file, [IO.FileMode]::Create, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 4096, ($noBuffer -bor [IO.FileOptions]::WriteThrough))
      $w = [Diagnostics.Stopwatch]::StartNew(); for ($i = 0; $i -lt 256; $i++) { $f.Write($data, 0, 4MB) }; $f.Flush($true); $write = 1024 / $w.Elapsed.TotalSeconds
      $f.Position = 0; $w.Restart(); for ($i = 0; $i -lt 256; $i++) { [void]$f.Read($data, 0, 4MB) }; $read = 1024 / $w.Elapsed.TotalSeconds
      $n = 0; $w.Restart(); while ($w.Elapsed.TotalSeconds -lt 3) { $f.Position = 4096L * $rnd.Next(262144); [void]$f.Read($data, 0, 4096); $n++ }; $rr = $n / 3
      $n = 0; $w.Restart(); while ($w.Elapsed.TotalSeconds -lt 3) { $f.Position = 4096L * $rnd.Next(262144); $f.Write($data, 0, 4096); $n++ }; $rw = $n / 3
      $f.Close(); $text += " | write {0:N0} read {1:N0} MB/s, 4K read {2:N0} write {3:N0} per s" -f $write, $read, $rr, $rw
    }
    Remove-Item $file; $text
  }
  Send ($o -join "`n")
} catch { Send ("FAILED: $_ $($_.InvocationInfo.PositionMessage)`n" + ($o -join "`n")) }

# After disks-write.ps1 and a restart: the checksums still match, and a partition grows into the space behind it without a change of the data.
$ErrorActionPreference = 'Stop'
try {
  $o = foreach ($line in Get-Content C:\wvm-disks.txt) {
    $label, $sum = $line -split ' '; $v = Get-Volume -FileSystemLabel $label
    $same = { if ((Get-FileHash "$($v.DriveLetter):\data.bin" -Algorithm SHA256).Hash -eq $sum) { 'same' } else { 'DIFFERENT' } }
    $p = Get-Partition -DriveLetter $v.DriveLetter; $d = $p | Get-Disk; $text = "$label $($v.DriveLetter): disk $($d.Size) bytes, checksum $(& $same)"
    Update-Disk -Number $d.Number # the second GPT moves to the new end
    $max = (Get-PartitionSupportedSize -DriveLetter $v.DriveLetter).SizeMax
    if ($max - $p.Size -gt 100MB) { Resize-Partition -DriveLetter $v.DriveLetter -Size $max; $text += ", grown from {0:N2} to {1:N2} GB, checksum {2}" -f ($p.Size / 1GB), ((Get-Volume -DriveLetter $v.DriveLetter).Size / 1GB), (& $same) }
    $text += ', chkdsk ' + (Repair-Volume -DriveLetter $v.DriveLetter -Scan); $text
  }
  Send ($o -join "`n")
} catch { Send ("FAILED: $_ $($_.InvocationInfo.PositionMessage)`n" + ($o -join "`n")) }

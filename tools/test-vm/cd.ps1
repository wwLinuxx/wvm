# The CD drives, and the checksum of every file on the CDs in them.
$ErrorActionPreference = 'Stop'
try {
  $o = foreach ($d in [IO.DriveInfo]::GetDrives() | ? DriveType -eq 'CDRom') {
    if (-not $d.IsReady) { "$($d.Name) empty"; continue }
    "$($d.Name) $($d.VolumeLabel) $($d.DriveFormat) $($d.TotalSize) bytes"
    Get-ChildItem $d.Name -Recurse -File | % { "  $($_.Name) $($_.Length) " + (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower() }
  }
  Send ($o -join "`n")
} catch { Send "FAILED: $_" }

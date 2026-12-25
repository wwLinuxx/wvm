# Asks the disk for its device statistics (READ LOG EXT, log 4) three times while a program writes, as Windows does about 11 minutes after
# each start. A disk that refuses makes Windows reset the port and repeat other requests: event 153. Must say "events 0".
$ErrorActionPreference='SilentlyContinue'; $o=@(); $t=Get-Date
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles; using System.IO;
public static class DiskLog {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFile(string n, uint a, uint s, IntPtr p, uint c, uint f, IntPtr t);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool DeviceIoControl(SafeFileHandle h, uint c, byte[] i, int il, byte[] o, int ol, out int r, IntPtr v);
  public static string Read(byte log, byte page) {
    using (var h = CreateFile(@"\\.\PhysicalDrive0", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero)) {
      if (h.IsInvalid) return "no access " + Marshal.GetLastWin32Error();
      var b = new byte[48 + 512]; b[0] = 48; b[2] = 1 | 2 | 8; b[9] = 2; b[12] = 5; b[24] = 48; // ATA_PASS_THROUGH_EX: data in, 48 bits, 512 bytes, 5 s
      b[41] = 1; b[42] = log; b[43] = page; b[45] = 0xA0; b[46] = 0x2F; int r;
      if (!DeviceIoControl(h, 0x4D02C, b, b.Length, b, b.Length, out r, IntPtr.Zero)) return "error " + Marshal.GetLastWin32Error();
      int sum = 0; for (int i = 48; i < b.Length; i++) sum += b[i];
      return ((b[46] & 1) != 0 ? "refused" : "answered") + ", first bytes " + BitConverter.ToString(b, 48, 12) + ", sum " + sum;
    }
  }
}
'@
$job=Start-Job { $f="$env:TEMP\wvm-io.bin"; $b=New-Object byte[] 4096; $s=New-Object IO.FileStream($f,'Create','ReadWrite','None',4096,[IO.FileOptions]::WriteThrough)
  $e=(Get-Date).AddSeconds(12); $r=New-Object Random; while((Get-Date) -lt $e){ $s.Position=4096*$r.Next(0,20000); $s.Write($b,0,4096) }; $s.Close(); Remove-Item $f }
Start-Sleep 6; foreach($i in 1..3){ $o+="statistics: "+[DiskLog]::Read(4,0); Start-Sleep 1 }
$o+="directory: "+[DiskLog]::Read(0,0); $o+="page that is not there: "+[DiskLog]::Read(4,1)
Wait-Job $job -Timeout 25|Out-Null; Start-Sleep 1
$e=@(Get-WinEvent -FilterHashtable @{LogName='System';Id=153,129,11,51,7;StartTime=$t}); $o+="events $($e.Count) "+(@($e|%{$_.Id}) -join ',')
$o+="log that is not there, which has to be refused: "+[DiskLog]::Read(0x42,0) # after the count, for it brings such an event itself
Send ($o -join "`n")

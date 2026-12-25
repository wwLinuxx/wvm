# Changes the resolution about twice a second between three sizes for 60 seconds (a test for taking pictures of the screen meanwhile).
Add-Type @'
using System; using System.Runtime.InteropServices;
public class Res {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] public struct Mode {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string name; public short spec, driver, size, extra; public int fields, x, y, orientation, fixedOutput;
    public short color, duplex, yres, tt, collate; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string form; public short logPixels; public int bits, width, height, flags, hz, a, b, c, d, e, f, g, h; }
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern int EnumDisplaySettings(string d, int n, ref Mode m);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettings(ref Mode m, int flags);
  public static int Set(int w, int h) { var m = new Mode(); m.size = (short)Marshal.SizeOf(typeof(Mode)); EnumDisplaySettings(null, -1, ref m); m.width = w; m.height = h; m.fields = 0x180000; return ChangeDisplaySettings(ref m, 0); }
}
'@
Send 'changing'
$sizes = (1920, 1080), (1280, 800), (1440, 900); $end = (Get-Date).AddSeconds(60); $n = 0; $failed = 0
while ((Get-Date) -lt $end) { $s = $sizes[$n % 3]; if ([Res]::Set($s[0], $s[1]) -ne 0) { $failed++ }; $n++; Start-Sleep -Milliseconds 400 }
[void][Res]::Set(1920, 1080)
Invoke-WebRequest -UseBasicParsing -Method Post -Uri http://10.0.2.100:8099/changes -Body "$n changes, $failed refused" | Out-Null

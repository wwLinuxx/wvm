# Whether programs agree on the processor: WMI, the registry, CPUID in a 64-bit and a 32-bit program; AVX2, hardware errors, licence (only read).
$ErrorActionPreference = 'SilentlyContinue'
$code = @'
$t = Add-Type -PassThru -TypeDefinition @"
using System; using System.Runtime.InteropServices; using System.Text;
public class Id {
  [DllImport("kernel32")] static extern IntPtr VirtualAlloc(IntPtr a, IntPtr n, uint t, uint p);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate void F(uint leaf, uint[] r);
  // 7 * 7 + 7 in eight lanes with vpbroadcastd, vpmulld and vpaddd on 256-bit registers
  static string Avx2() {
    if (IntPtr.Size != 8) return "not tried";
    byte[] c = {0xC5,0xF9,0x6E,0xC1, 0xC4,0xE2,0x7D,0x58,0xC0, 0xC4,0xE2,0x7D,0x40,0xC8, 0xC5,0xF5,0xFE,0xC8, 0xC5,0xFE,0x7F,0x0A, 0xC5,0xF8,0x77, 0xC3};
    IntPtr p = VirtualAlloc(IntPtr.Zero, (IntPtr)4096, 0x3000, 0x40); Marshal.Copy(c, 0, p, c.Length); var r = new uint[8]; ((F)Marshal.GetDelegateForFunctionPointer(p, typeof(F)))(7, r);
    return Array.TrueForAll(r, x => x == 56) ? "right" : "WRONG " + string.Join(" ", r);
  }
  public static string Read() {
    byte[] c = IntPtr.Size == 8 ? new byte[]{0x53,0x49,0x89,0xD0,0x89,0xC8,0x31,0xC9,0x0F,0xA2,0x41,0x89,0x00,0x41,0x89,0x58,0x04,0x41,0x89,0x48,0x08,0x41,0x89,0x50,0x0C,0x5B,0xC3}
      : new byte[]{0x53,0x57,0x8B,0x44,0x24,0x0C,0x8B,0x7C,0x24,0x10,0x31,0xC9,0x0F,0xA2,0x89,0x07,0x89,0x5F,0x04,0x89,0x4F,0x08,0x89,0x57,0x0C,0x5F,0x5B,0xC3};
    IntPtr p = VirtualAlloc(IntPtr.Zero, (IntPtr)4096, 0x3000, 0x40); Marshal.Copy(c, 0, p, c.Length); var f = (F)Marshal.GetDelegateForFunctionPointer(p, typeof(F));
    var r = new uint[4]; f(1, r); uint s = r[0]; string name = ""; for (uint l = 0x80000002; l <= 0x80000004; l++) { f(l, r); foreach (var x in r) name += Encoding.ASCII.GetString(BitConverter.GetBytes(x)); }
    f(7, r); return string.Format("{0}-bit: leaf 1 = {1:X8}, family {2} model {3} stepping {4}, AVX2 {5}, AVX-512 {6}, hybrid {7}, {8}, AVX2 program {9}", IntPtr.Size * 8, s, (s >> 8) & 15, (s >> 4 & 15) | (s >> 12 & 0xF0), s & 15, r[1] >> 5 & 1, r[1] >> 16 & 1, r[3] >> 15 & 1, name.Trim('\0'), Avx2());
  }
}
"@
[Id]::Read()
'@
$file = "$env:TEMP\wvm-id.ps1"; $code | Set-Content $file
$c = Get-CimInstance Win32_Processor; $k = Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0'
$o = @("WMI: $($c.Name) | $($c.Description) | id $($c.ProcessorId)", "registry: $($k.ProcessorNameString) | $($k.Identifier) | $($k.VendorIdentifier)")
foreach ($shell in 'System32', 'SysWOW64') { $o += "CPUID " + ((& "$env:windir\$shell\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $file 2>&1 | select -First 2) -join ' ') }
Remove-Item $file
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$o += "hardware errors since the start: " + @(Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $boot}).Count + ", blue screens: " + @(Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; StartTime = $boot}).Count
$l = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey is not null and ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f'"
$o += "licence status (1 = licensed, 5 = notification): $($l.LicenseStatus), reason 0x{0:X8}" -f $l.LicenseStatusReason
Send ($o -join "`n")

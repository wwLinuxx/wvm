# Shows the scale of the screen and sets it: percent, or 0 to only show it. Uses the call that Windows Settings uses.
$want=150
try { Add-Type @'
using System; using System.Runtime.InteropServices;
public class S {
 [StructLayout(LayoutKind.Sequential)] public struct L { public uint lo; public int hi; }
 [StructLayout(LayoutKind.Sequential)] public struct H { public int type; public int size; public L id; public uint src; }
 [StructLayout(LayoutKind.Sequential)] public struct G { public H h; public int min; public int cur; public int max; }
 [StructLayout(LayoutKind.Sequential)] public struct W { public H h; public int rel; }
 [DllImport("user32")] static extern int GetDisplayConfigBufferSizes(uint f,out uint p,out uint m);
 [DllImport("user32")] static extern int QueryDisplayConfig(uint f,ref uint p,byte[] pa,ref uint m,byte[] ma,IntPtr t);
 [DllImport("user32")] static extern int DisplayConfigGetDeviceInfo(ref G g);
 [DllImport("user32")] static extern int DisplayConfigSetDeviceInfo(ref W w);
 static int[] P={100,125,150,175,200,225,250,300,350,400,450,500};
 public static string Run(int want){ uint p,m; GetDisplayConfigBufferSizes(2,out p,out m); byte[] a=new byte[p*72],b=new byte[m*64]; int rc=QueryDisplayConfig(2,ref p,a,ref m,b,IntPtr.Zero); string o="paths="+p+" rc="+rc;
  for(int i=0;i<p;i++){ H h; h.type=-3; h.size=32; h.id.lo=BitConverter.ToUInt32(a,i*72); h.id.hi=BitConverter.ToInt32(a,i*72+4); h.src=BitConverter.ToUInt32(a,i*72+8); G g=new G(); g.h=h; rc=DisplayConfigGetDeviceInfo(ref g); int rec=-g.min; o+="\nnow "+P[rec+g.cur]+"% recommended "+P[rec]+"% max "+P[rec+g.max]+"% rc="+rc;
   if(want>0){ W w=new W(); w.h=h; w.h.type=-4; w.h.size=24; w.rel=Array.IndexOf(P,want)-rec; o+="\nset "+want+"% rc="+DisplayConfigSetDeviceInfo(ref w); } } return o; } }
'@
$z=[S]::Run($want); Start-Sleep 2; $z+="`n"+[S]::Run(0); $z+="`n"+((Get-ChildItem 'HKCU:\Control Panel\Desktop\PerMonitorSettings'|?{$_.PSChildName -match 'NOEDID'}|%{"$($_.PSChildName)=$($_.GetValue('DpiValue'))"}) -join "`n") } catch { $z=($Error|select -First 4|Out-String) }
Send $z

# Programs that take memory and give it back all the time, while another program throws their pages out, for the number of whole minutes in WVM_TEST_ARGS (2).
# Windows then takes away whole page tables of programs that run, and puts others in their place. On 27 December a program went on through an old one and wrote
# into five page tables of other programs (tools/test-page-tables/tables.c shows it without Windows). Every page says what it holds; a thread looks at pages that another thread wrote.
# A second number is gigabytes that other programs fill meanwhile, so that Windows needs what it threw out. A blue screen shows as "no result".
# Give "run" enough seconds: tools/test-vm.sh run tools/test-vm/take-memory.ps1 200
$ErrorActionPreference='Stop'; $given=@("$WvmArgs".Trim() -split '\s+'); $minutes=[double]$given[0]; if(!$minutes){$minutes=2}; $fill=[int]$given[1]; $seconds=[int]($minutes*60)
$W="$env:TEMP\take-memory"
try {
Remove-Item $W -Recurse -Force -ErrorAction SilentlyContinue; New-Item $W -ItemType Directory|Out-Null
Set-Content "$W\t.cs" @'
using System; using System.IO; using System.Threading; using System.Runtime.InteropServices; using System.Diagnostics;
static unsafe class T {
  [DllImport("kernel32", SetLastError=true)] static extern IntPtr VirtualAlloc(IntPtr at, UIntPtr size, uint type, uint protect);
  [DllImport("kernel32", SetLastError=true)] static extern bool VirtualFree(IntPtr at, UIntPtr size, uint type);
  [DllImport("kernel32", SetLastError=true)] static extern bool K32EmptyWorkingSet(IntPtr process);
  const int R = 96, SIZE = 1 << 21; static byte* at; static object[] gate = new object[R]; static ulong[] gen = new ulong[R]; static int[] pages = new int[R];
  static long wrong, taken, looks; static string first = ""; static volatile bool stop;
  static ulong Tag(int r, int p) { return 0xA500000000000000UL | (ulong)r << 44 | (ulong)p << 32 | gen[r] & 0xffffffff; }
  static void Look(int r) {
    for (int p = 0; p < pages[r]; p++) { ulong* q = (ulong*)(at + (long)r * SIZE + p * 4096L); ulong t = Tag(r, p);
      for (int i = 0; i < 512; i += 73) if (q[i] != t) { if (Interlocked.Increment(ref wrong) == 1) first = " (first: wanted " + t.ToString("x") + ", got " + q[i].ToString("x") + ")"; break; } }
    Interlocked.Increment(ref looks);
  }
  static void Take(int r, uint x) {
    IntPtr a = (IntPtr)(at + (long)r * SIZE);
    if (pages[r] > 0) { Look(r); if ((x & 3) == 0) VirtualFree(a, (UIntPtr)SIZE, 0x4000); else { VirtualFree(a, UIntPtr.Zero, 0x8000); pages[r] = -1; } }
    if (pages[r] == -1 && VirtualAlloc(a, (UIntPtr)SIZE, 0x2000, 4) == IntPtr.Zero) return; // somebody else took the place
    int n = 1 + (int)(x >> 8) % 200; if (VirtualAlloc(a, (UIntPtr)(n * 4096L), 0x1000, 4) == IntPtr.Zero) { pages[r] = 0; return; }
    gen[r]++; pages[r] = n; for (int p = 0; p < n; p++) { ulong* q = (ulong*)(at + (long)r * SIZE + p * 4096L); ulong t = Tag(r, p); for (int i = 0; i < 512; i++) q[i] = t; }
    Interlocked.Increment(ref taken);
  }
  static void Work(object o) { uint x = (uint)(int)o * 2654435761u + (uint)Process.GetCurrentProcess().Id;
    while (!stop) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; int r = (int)((x >> 4) % R); lock (gate[r]) { if ((x & 7) < 5) Look(r); else Take(r, x >> 3); } } }
  static int Main(string[] v) {
    int seconds = int.Parse(v[1]); Stopwatch t = Stopwatch.StartNew();
    if (v[0] == "throw") { long n = 0; while (t.Elapsed.TotalSeconds < seconds) { foreach (Process p in Process.GetProcessesByName("t")) { try { if (p.Id != Process.GetCurrentProcess().Id && K32EmptyWorkingSet(p.Handle)) n++; } catch { } p.Dispose(); } Thread.Sleep(20); }
      File.WriteAllText(v[2], "0 0 0 " + n); return 0; }
    if (v[0] == "fill") { byte[][] b = new byte[4][]; for (int i = 0; i < 4; i++) b[i] = new byte[1 << 28]; while (t.Elapsed.TotalSeconds < seconds) foreach (byte[] x in b) { for (int i = 0; i < x.Length; i += 4096) x[i]++; Thread.Sleep(200); } return 0; }
    at = (byte*)VirtualAlloc(IntPtr.Zero, (UIntPtr)((ulong)R * SIZE + SIZE), 0x2000, 4); VirtualFree((IntPtr)at, UIntPtr.Zero, 0x8000); at = (byte*)(((ulong)at + SIZE - 1) & ~(ulong)(SIZE - 1));
    for (int r = 0; r < R; r++) { gate[r] = new object(); pages[r] = -1; }
    Thread[] w = new Thread[4]; for (int i = 0; i < 4; i++) { w[i] = new Thread(Work, 1 << 20); w[i].Start(i + 1); }
    while (t.Elapsed.TotalSeconds < seconds) Thread.Sleep(200); stop = true; foreach (Thread x in w) x.Join();
    File.WriteAllText(v[2], wrong + " " + taken + " " + looks + " 0" + first); return 0;
  }
}
'@
$csc="$env:windir\Microsoft.NET\Framework64\v4.0.30319\csc.exe"; $said=& $csc /nologo /unsafe /optimize+ /platform:x64 "/out:$W\t.exe" "$W\t.cs" | Out-String; if(!(Test-Path "$W\t.exe")){throw "it does not build: $said"}
$ps=@(1..6|%{Start-Process "$W\t.exe" "work $seconds $W\$_.txt" -PassThru -WindowStyle Hidden}); $ps+=Start-Process "$W\t.exe" "throw $seconds $W\throw.txt" -PassThru -WindowStyle Hidden
if($fill){1..$fill|%{Start-Process "$W\t.exe" "fill $seconds" -WindowStyle Hidden}}
$late=0; $crash=0; $ps|%{if(!$_.WaitForExit(($seconds+60)*1000)){$late++}elseif($_.ExitCode){$crash++}}
$n=@(0,0,0,0); $first=''; Get-Content "$W\*.txt"|%{$x=$_ -split ' ',5; 0..3|%{$n[$_]+=[long]$x[$_]}; if($x[4]){$first=$x[4]}}
Send "minutes $minutes, filled $fill GB, taken $($n[1]), looked at $($n[2]), thrown out $($n[3]), wrong $($n[0]) $first, crashed $crash, not ended $late"
} catch { Send "take-memory failed: $_" }
Remove-Item $W -Recurse -Force -ErrorAction SilentlyContinue

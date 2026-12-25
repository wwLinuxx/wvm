# Makes Windows move pages that are in use, kernel stacks among them, for the number of whole minutes in WVM_TEST_ARGS (2). In normal work it does so now and then:
# on 23 December it had moved 1,769 stack pages in 76 minutes when a write to one was lost and Windows stopped with a blue screen (engine/accessed-bit.patch).
# One program asks for pages of 2 MB again and again while memory is in pieces, so Windows has to clear such places first. Others keep 800 threads busy in the
# kernel, with pipes, and look at what comes back. The version without that repair stopped after 35 seconds
# of this. A blue screen shows as "no result". Give "run" enough seconds: tools/test-vm.sh run tools/test-vm/move-pages.ps1 200
$ErrorActionPreference='Stop'; $minutes=[double]("$WvmArgs".Trim() -split '\s+')[0]; if(!$minutes){$minutes=2}; $seconds=[int]($minutes*60)
$W='C:\Windows\Temp\move-pages'
try {
Remove-Item $W -Recurse -Force -ErrorAction SilentlyContinue; New-Item $W -ItemType Directory|Out-Null
Set-Content "$W\m.cs" @'
using System; using System.IO; using System.Threading; using System.Runtime.InteropServices; using System.Diagnostics;
static class M {
  [DllImport("kernel32", SetLastError=true)] static extern IntPtr VirtualAlloc(IntPtr at, UIntPtr size, uint type, uint protect);
  [DllImport("kernel32", SetLastError=true)] static extern bool VirtualFree(IntPtr at, UIntPtr size, uint type);
  [DllImport("kernel32")] static extern bool CreatePipe(out IntPtr r, out IntPtr w, IntPtr sa, uint size);
  [DllImport("kernel32")] static extern unsafe bool WriteFile(IntPtr h, byte* b, uint n, out uint done, IntPtr o);
  [DllImport("kernel32")] static extern unsafe bool ReadFile(IntPtr h, byte* b, uint n, out uint done, IntPtr o);
  [DllImport("kernel32")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32")] static extern IntPtr GetCurrentProcess();
  [DllImport("advapi32", SetLastError=true)] static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr token);
  [DllImport("advapi32", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool LookupPrivilegeValue(string s, string name, out long luid);
  [StructLayout(LayoutKind.Sequential, Pack=4)] struct TP { public uint n; public long luid; public uint attr; }
  [DllImport("advapi32", SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr t, bool all, ref TP p, uint len, IntPtr a, IntPtr b);
  static long wrong, rounds;
  static unsafe void Work(object o) {
    int me = (int)o; IntPtr r, w; if (!CreatePipe(out r, out w, IntPtr.Zero, 8192)) return; byte* a = stackalloc byte[2048], b = stackalloc byte[2048]; uint x = (uint)me * 2654435761u + 1;
    for (int k = 0; k < 400; k++) {
      x ^= x << 13; x ^= x >> 17; x ^= x << 5; uint n = 64 + x % 1900, d;
      for (uint i = 0; i < n; i += 8) *(ulong*)(a + i) = ((ulong)x << 32) + i;
      if (!WriteFile(w, a, n, out d, IntPtr.Zero) || d != n) Interlocked.Increment(ref wrong);
      if ((k & 7) == 0) Thread.Sleep((int)(x >> 8) % 4);
      if (!ReadFile(r, b, n, out d, IntPtr.Zero) || d != n) Interlocked.Increment(ref wrong);
      for (uint i = 0; i + 8 <= n; i += 8) if (*(ulong*)(b + i) != ((ulong)x << 32) + i) { Interlocked.Increment(ref wrong); break; }
    }
    CloseHandle(r); CloseHandle(w); Interlocked.Increment(ref rounds);
  }
  static void Say(string file, long cycles, long got, long none, int last, int err) { File.WriteAllText(file, cycles + " rounds, " + got * 16 + " large pages, " + none + " refused, last error " + last + ", privilege " + err); }
  static unsafe int Main(string[] v) {
    int seconds = int.Parse(v[1]); string file = v[2]; Stopwatch t = Stopwatch.StartNew();
    if (v[0] == "work") {
      Thread[] th = new Thread[200]; int n = 0;
      while (t.Elapsed.TotalSeconds < seconds) { for (int i = 0; i < th.Length; i++) if (th[i] == null || !th[i].IsAlive) { th[i] = new Thread(Work, 65536); th[i].Start(++n); } Thread.Sleep(20); }
      foreach (Thread x in th) if (x != null) x.Join(20000);
      File.WriteAllText(file, rounds + " " + wrong); return 0;
    }
    IntPtr token; OpenProcessToken(GetCurrentProcess(), 0x28, out token); TP p = new TP(); p.n = 1; p.attr = 2; LookupPrivilegeValue(null, "SeLockMemoryPrivilege", out p.luid); AdjustTokenPrivileges(token, false, ref p, 0, IntPtr.Zero, IntPtr.Zero);
    long got = 0, none = 0, cycles = 0; int err = Marshal.GetLastWin32Error(), last = 0; const long SMALL = 1L << 30, BIG = 32L << 20; IntPtr[] big = new IntPtr[96];
    Say(file, 0, 0, 0, 0, err);
    while (t.Elapsed.TotalSeconds < seconds) {
      byte* s = (byte*)VirtualAlloc(IntPtr.Zero, (UIntPtr)SMALL, 0x3000, 4); if (s != null) { for (long i = 0; i < SMALL; i += 4096) s[i] = 1; for (long i = 0; i < SMALL; i += 16384) VirtualFree((IntPtr)(s + i), (UIntPtr)12288UL, 0x4000); }
      for (int i = 0; i < big.Length && t.Elapsed.TotalSeconds < seconds; i++) { big[i] = VirtualAlloc(IntPtr.Zero, (UIntPtr)BIG, 0x20003000, 4); if (big[i] == IntPtr.Zero) { none++; last = Marshal.GetLastWin32Error(); if (none % 3 == 2) break; } else got++; }
      for (int i = 0; i < big.Length; i++) if (big[i] != IntPtr.Zero) { VirtualFree(big[i], UIntPtr.Zero, 0x8000); big[i] = IntPtr.Zero; }
      if (s != null) VirtualFree((IntPtr)s, UIntPtr.Zero, 0x8000); cycles++;
      Say(file, cycles, got, none, last, err);
    }
    Say(file, cycles, got, none, last, err); return 0;
  }
}
'@
$csc="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"; $built=& $csc /nologo /unsafe /o+ /out:$W\m.exe $W\m.cs 2>&1
if(!(Test-Path $W\m.exe)){ throw "$built" }
# Only SYSTEM may ask for large pages by default. The task is taken away again at the end.
Register-ScheduledTask -TaskName wvm-move-pages -Force -User SYSTEM -RunLevel Highest -Action (New-ScheduledTaskAction -Execute "$W\m.exe" -Argument "move $seconds $W\moved.txt")|Out-Null
Start-ScheduledTask wvm-move-pages
$ps=@(1..4|%{Start-Process "$W\m.exe" "work $seconds $W\w$_.txt" -PassThru -WindowStyle Hidden}); $late=0; $ps|%{if(!$_.WaitForExit(($seconds+60)*1000)){$late++}}
$n=0; $bad=0; Get-Content $W\w*.txt|%{$x=$_ -split ' '; $n+=[long]$x[0]; $bad+=[long]$x[1]}
Send "minutes $minutes, threads done $n, wrong answers $bad, programs that did not end $late, large pages: $(Get-Content $W\moved.txt)"
} catch { Send "FAILED: $_" } finally { Unregister-ScheduledTask wvm-move-pages -Confirm:$false -ErrorAction SilentlyContinue; Start-Sleep 1; Remove-Item $W -Recurse -Force -ErrorAction SilentlyContinue }

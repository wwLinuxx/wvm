# A short speed test of the processor: one thread, floating point, all threads, copying memory, SHA-256. About 10 seconds.
# Run it for each setting in turn, at least twice, with the Mac on power.
Add-Type @'
using System; using System.Diagnostics; using System.Threading; using System.Security.Cryptography;
public class Cpu {
  static int Primes(int n) { int c = 0; for (int i = 2; i < n; i++) { bool p = true; for (int j = 2; j * j <= i; j++) if (i % j == 0) { p = false; break; } if (p) c++; } return c; }
  static double Floats(int n) { double s = 0; for (int i = 1; i < n; i++) s += Math.Sqrt(i) * 1.0000001 / (i + 0.5); return s; }
  static double Time(Action a) { var w = Stopwatch.StartNew(); a(); return w.Elapsed.TotalSeconds; }
  public static string Run() {
    int n = Environment.ProcessorCount; Primes(1000); Floats(1000);
    double one = Time(() => Primes(3000000)), f = Time(() => Floats(150000000));
    double all = Time(() => { var t = new Thread[n]; for (int i = 0; i < n; i++) { t[i] = new Thread(() => Primes(3000000)); t[i].Start(); } foreach (var x in t) x.Join(); });
    var a = new byte[256 << 20]; var b = new byte[256 << 20];
    double mem = Time(() => { for (int i = 0; i < 8; i++) Buffer.BlockCopy(a, 0, b, 0, a.Length); });
    double sha = Time(() => { using (var h = SHA256.Create()) h.ComputeHash(a); });
    return string.Format("one thread {0:N2} s, floats {1:N2} s, {2} threads {3:N2} s, copy {4:N1} GB/s, SHA-256 {5:N0} MB/s", one, f, n, all, 2 / mem, 256 / sha);
  }
}
'@
Send ((Get-CimInstance Win32_Processor).Name + "`n" + [Cpu]::Run() + "`n" + [Cpu]::Run())

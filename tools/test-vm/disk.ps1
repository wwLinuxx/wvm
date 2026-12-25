# Reads up to 2 GB of files from the image and reports the speed. Files that were read before come from the memory of Windows or the Mac.
$ErrorActionPreference = 'SilentlyContinue'
$limit = 2GB; $sum = 0; $n = 0; $buffer = New-Object byte[] 1048576
$roots = 'C:\Program Files\Microsoft Visual Studio', 'C:\Program Files (x86)\Windows Kits', 'C:\Program Files\Microsoft VS Code'
$watch = [Diagnostics.Stopwatch]::StartNew()
:all foreach ($root in $roots) {
  foreach ($file in [IO.Directory]::EnumerateFiles($root, '*', 'AllDirectories')) {
    try { $f = [IO.File]::Open($file, 'Open', 'Read', 'ReadWrite') } catch { continue }
    while (($r = $f.Read($buffer, 0, $buffer.Length)) -gt 0) { $sum += $r }
    $f.Close(); $n++
    if ($sum -gt $limit -or $watch.Elapsed.TotalSeconds -gt 40) { break all }
  }
}
Send ("{0} files, {1:N0} MB in {2:N1} s = {3:N0} MB/s" -f $n, ($sum/1MB), $watch.Elapsed.TotalSeconds, ($sum/1MB/$watch.Elapsed.TotalSeconds))

# Opens a WebView2 window, runs a page with JavaScript and WebGL in it and reports what it says. Needs the WebView2 DLLs of Visual Studio.
$ErrorActionPreference = 'Stop'
try {
  $dll = Get-ChildItem 'C:\Program Files\Microsoft Visual Studio' -Recurse -Filter Microsoft.Web.WebView2.WinForms.dll -ErrorAction SilentlyContinue | select -First 1
  Add-Type -AssemblyName System.Windows.Forms; Add-Type -Path (Join-Path $dll.DirectoryName Microsoft.Web.WebView2.Core.dll), $dll.FullName
  [Microsoft.Web.WebView2.Core.CoreWebView2Environment]::SetLoaderDllFolderPath((Join-Path $dll.DirectoryName 'runtimes\win-x64\native'))
  $f = New-Object Windows.Forms.Form -Property @{Width = 900; Height = 600; Text = 'WVM test'; TopMost = $true}
  $v = New-Object Microsoft.Web.WebView2.WinForms.WebView2 -Property @{Dock = 'Fill'}
  $v.CreationProperties = New-Object Microsoft.Web.WebView2.WinForms.CoreWebView2CreationProperties -Property @{UserDataFolder = "$env:TEMP\wvm-webview"}
  $f.Controls.Add($v); $script:answer = 'no answer'; $w = [Diagnostics.Stopwatch]::StartNew()
  $v.add_CoreWebView2InitializationCompleted({ param($s, $e) if (-not $e.IsSuccess) { $script:answer = "failed: $($e.InitializationException)"; $f.Close() } })
  $v.add_WebMessageReceived({ param($s, $e) $script:answer = $e.TryGetWebMessageAsString(); $f.Close() })
  $v.EnsureCoreWebView2Async($null) | Out-Null
  $page = '<body style="background:#246"><canvas id=c width=600 height=400></canvas><script>const g=c.getContext("webgl2");const d=g&&g.getExtension("WEBGL_debug_renderer_info");let n=0,t=performance.now(),s=0;for(let i=1;i<5e7;i++)s+=Math.sqrt(i)%3;t=performance.now()-t;const b=performance.now();function p(){if(g){g.clearColor(n%60/60,.5,.2,1);g.clear(16384)}if(++n<120)requestAnimationFrame(p);else chrome.webview.postMessage((g?g.getParameter(d?d.UNMASKED_RENDERER_WEBGL:g.RENDERER):"no WebGL")+" | script "+t.toFixed(0)+" ms | 120 frames in "+(performance.now()-b).toFixed(0)+" ms | "+navigator.userAgent)}p()</script>'
  $v.add_CoreWebView2InitializationCompleted({ $v.CoreWebView2.NavigateToString($page) }.GetNewClosure())
  $t = New-Object Windows.Forms.Timer -Property @{Interval = 40000}; $t.add_Tick({ $f.Close() }); $t.Start()
  $f.ShowDialog() | Out-Null
  Send ("WebView2 {0}, {1:N1} s: {2}" -f [Microsoft.Web.WebView2.Core.CoreWebView2Environment]::GetAvailableBrowserVersionString(), $w.Elapsed.TotalSeconds, $script:answer)
} catch { Send "FAILED: $_" }

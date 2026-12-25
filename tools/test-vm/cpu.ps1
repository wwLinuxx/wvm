# The processor that Windows sees, errors since the start and the state of the licence. It only reads; the line with the part of
# the product key is left out. The speed is in cpu-speed.ps1.
$ErrorActionPreference = 'SilentlyContinue'
$c = Get-CimInstance Win32_Processor
$o = @("cpu: $($c.Name) | Family $($c.Family) | $($c.Description) | cores $($c.NumberOfCores) | threads $($c.NumberOfLogicalProcessors) | $($c.MaxClockSpeed) MHz | id $($c.ProcessorId)")
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$o += Get-WinEvent -FilterHashtable @{LogName = 'System'; Level = 1, 2; StartTime = $boot} | group ProviderName, Id | % { "error: $($_.Count) x $($_.Name) " + ($_.Group[0].Message -split "`n")[0] }
$o += cscript //nologo C:\Windows\System32\slmgr.vbs /dli | ? { $_.Trim() -and $_ -notmatch 'частич|Partial|ключа' } | % { "licence: $_" }
$l = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey is not null and ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f'"
$o += "licence status (1 = licensed): $($l.LicenseStatus) grace minutes $($l.GracePeriodRemaining) reason 0x{0:X8}" -f $l.LicenseStatusReason
Send ($o -join "`n")

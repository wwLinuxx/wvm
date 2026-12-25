# What Windows sees of the settings of the VM: disks, CD drives, network adapter, clock, shared folders, graphics.
$ErrorActionPreference = 'SilentlyContinue'
$o = @("admin: " + ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
$o += Get-Disk | sort Number | % { "disk $($_.Number): $($_.Size) bytes, $($_.PartitionStyle), $($_.OperationalStatus), $($_.HealthStatus), $($_.BusType), offline=$($_.IsOffline), readonly=$($_.IsReadOnly), $($_.FriendlyName)" }
$o += Get-CimInstance Win32_CDROMDrive | % { "cd $($_.Drive) loaded=$($_.MediaLoaded) $($_.VolumeName): " + ((Get-ChildItem "$($_.Drive)\" | select -First 5).Name -join ', ') }
$o += Get-NetAdapter -Physical | % { "net $($_.Name): $($_.MacAddress) $($_.Status) $($_.LinkSpeed) ip " + ((Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4).IPAddress -join ', ') }
$o += "internet: " + ($(foreach ($to in '1.1.1.1', '8.8.8.8') { $c = New-Object Net.Sockets.TcpClient; $r = $false; try { $r = $c.ConnectAsync($to, 443).Wait(3000) } catch {}; "$to $r" }) -join ', ')
$o += "remote desktop: deny=" + (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server').fDenyTSConnections + " listening=" + [bool](Get-NetTCPConnection -LocalPort 3389 -State Listen)
$o += "clock: utc " + (Get-Date).ToUniversalTime().ToString('HH:mm:ss') + " local " + (Get-Date).ToString('HH:mm:ss') + " zone " + (Get-TimeZone).BaseUtcOffset + " RealTimeIsUniversal=" + (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation').RealTimeIsUniversal
$o += "shares: " + ((Get-ChildItem '\\vmware-host\Shared Folders\' | % { $_.Name + ' (' + ((Get-ChildItem $_.FullName | select -First 3).Name -join ', ') + ')' }) -join '; ')
$o += Get-CimInstance Win32_VideoController | % { "graphics: $($_.Name) $($_.CurrentHorizontalResolution)x$($_.CurrentVerticalResolution) driver $($_.DriverVersion) $($_.Status)" }
$o += "up since start: {0:N0} s" -f ((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalSeconds
Send ($o -join "`n")

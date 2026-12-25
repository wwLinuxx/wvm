# The way to the network: addresses (without the last number), gateway, internet by address and by name, shared folders, clipboard.
$ErrorActionPreference = 'SilentlyContinue'
$o = Get-NetIPConfiguration | ? { $_.NetAdapter.Status -eq 'Up' } | % { "$($_.InterfaceAlias): $($_.NetAdapter.MacAddress) ip $($_.IPv4Address.IPAddress -replace '\.\d+$', '.x') gateway $([bool]$_.IPv4DefaultGateway) dns $([bool]$_.DNSServer.ServerAddresses)" }
$o += foreach ($to in '1.1.1.1', 'www.microsoft.com') { $c = New-Object Net.Sockets.TcpClient; $r = $false; try { $r = $c.ConnectAsync($to, 443).Wait(5000) } catch {}; "tcp $to $r" }
$o += "shares: " + ((Get-ChildItem '\\vmware-host\Shared Folders\').Name -join ', ')
$o += "clipboard: " + (Get-Clipboard)
$o += "firewall blocks ping: " + -not (Get-NetFirewallRule -Name FPS-ICMP4-ERQ-In* | ? Enabled -eq 'True')
Send ($o -join "`n")

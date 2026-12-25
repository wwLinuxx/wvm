<# The names of VMware Tools in Windows: with "Look like an ordinary PC" on, its devices, services and program get ordinary names,
   and the graphics adapter the name of the GeForce card that comes nearest to the GPU of the Mac.
   Run it in Windows as administrator, once after VMware Tools was installed or updated:
     powershell -ExecutionPolicy Bypass -File pc-names.ps1          new names
     powershell -ExecutionPolicy Bypass -File pc-names.ps1 -Undo    the names of VMware again, and nothing of this script stays
   It changes names and hides the icon of VMware Tools next to the clock. Drivers, services and files stay as they are, and nothing gets faster.
   The task "PC names" runs a copy of it at each start of Windows, because the graphics driver writes its own names then. It also follows
   the setting: another Mac gives another card, and with the setting off the names of VMware come back.
   The old names are kept in HKLM\SOFTWARE\PC names. #>
param([switch]$Undo)
$ErrorActionPreference = 'Stop'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this as administrator.' }
Add-Type -Namespace PcNames -Name Device -MemberDefinition @'
[DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] static extern int CM_Locate_DevNodeW(out uint node, string id, uint flags);
[DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] static extern int CM_Set_DevNode_Registry_PropertyW(uint node, uint property, byte[] data, uint length, uint flags);
public static int Set(string id, uint property, string text) {
    uint node; int r = CM_Locate_DevNodeW(out node, id, 1); if (r != 0) return r; // 1: also a device that is not there now
    if (text == "") return CM_Set_DevNode_Registry_PropertyW(node, property, null, 0, 0);
    byte[] data = System.Text.Encoding.Unicode.GetBytes(text + "\0"); return CM_Set_DevNode_Registry_PropertyW(node, property, data, (uint)data.Length, 0);
}
'@
$kept = 'HKLM:\SOFTWARE\PC names'; $task = 'PC names'; $folder = "$env:ProgramFiles\PC names"; $copy = "$folder\pc-names.ps1"
$system = 'HKLM:\SYSTEM\CurrentControlSet'; $display = "$system\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
$tray = 'HKLM:\SOFTWARE\VMware, Inc.\VMware Tools'; $property = @{ DeviceDesc = 1; Mfg = 12; FriendlyName = 13 }; $failed = 0
$card = (Get-CimInstance Win32_ComputerSystem).OEMStringArray | Where-Object { $_ -like 'NVIDIA GeForce *' } | Select-Object -First 1 # from the PC, when the setting is on

function New-Name([string]$old) {
    switch -Regex (($old -split ';')[-1]) {
        '^Broadcom|^VMware, Inc' { return 'NVIDIA' }
        'SVGA 3D|SVGA.*Adapter' { return $card }
        'VMCI|vSockets' { return 'System Interface Device' }
        'Pointing Device' { return 'PS/2 Compatible Mouse' }
        'Host Guest Client' { return 'Shared Folders Redirector' }
        '^VMware Tools$' { return 'System Tools' }
        default { return $_ -replace 'VMware ' -replace 'SVGA', 'Graphics' }
    }
}
function Get-Name([string]$kind, [string]$where, [string]$value) {
    $path = if ($kind -eq 'device') { "$system\Enum\$where" } else { $where }
    if (Test-Path -LiteralPath $path) { (Get-Item -LiteralPath $path).GetValue($value, '', 'DoNotExpandEnvironmentNames') } # $null: the device or service is gone
}
function Set-Name([string]$kind, [string]$where, [string]$value, [string]$text) {
    if ($kind -eq 'device') { $r = [PcNames.Device]::Set($where, $property[$value], $text); if ($r) { throw "error $r" } }
    elseif ($text -eq '') { Remove-ItemProperty -LiteralPath $where -Name $value }
    elseif ($kind -eq 'number') { Set-ItemProperty -LiteralPath $where -Name $value -Value ([int]$text) -Type DWord }
    else { Set-ItemProperty -LiteralPath $where -Name $value -Value $text }
}
function Find-Name([string]$kind, [string]$where, [string]$value, [string]$pattern = 'VMware|vSockets') { # remembers a name of VMware
    $old = Get-Name $kind $where $value
    if ($null -ne $old -and $old -match $pattern) { Set-ItemProperty -LiteralPath $kept -Name "$kind|$where|$value" -Value ([string]$old) }
}

if ($card -and -not $Undo) {
    if (-not (Test-Path $kept)) { New-Item $kept -Force | Out-Null }
    foreach ($device in Get-CimInstance Win32_PnPEntity | Where-Object { "$($_.Name) $($_.Description) $($_.Service)" -match 'VMware|^.*vm3dmp' }) {
        Find-Name device $device.PNPDeviceID DeviceDesc; Find-Name device $device.PNPDeviceID FriendlyName
        if ($device.PNPDeviceID -like 'PCI\VEN_15AD&DEV_0405*') { Find-Name device $device.PNPDeviceID Mfg 'VMware|Broadcom' }
    }
    foreach ($key in Get-ChildItem $display -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d+$' -and "$($_.GetValue('MatchingDeviceId'))" -like 'PCI\VEN_15AD*' }) {
        foreach ($value in 'DriverDesc', 'HardwareInformation.AdapterString', 'HardwareInformation.ChipType') { Find-Name text "$display\$($key.PSChildName)" $value }
        Find-Name text "$display\$($key.PSChildName)" ProviderName 'VMware|Broadcom'
    }
    foreach ($key in Get-ChildItem "$system\Services") { if ("$($key.GetValue('DisplayName'))" -match 'VMware|vSockets') { Find-Name text "$system\Services\$($key.PSChildName)" DisplayName } }
    foreach ($key in Get-ChildItem HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall | Where-Object { $_.GetValue('DisplayName') -eq 'VMware Tools' }) {
        Find-Name text "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($key.PSChildName)" DisplayName
    }
    if ((Test-Path $tray) -and $null -eq (Get-Item $kept).GetValue("number|$tray|ShowTray")) { Set-ItemProperty $kept "number|$tray|ShowTray" ([string](Get-Item $tray).GetValue('ShowTray')) }
}
if (Test-Path $kept) {
    foreach ($entry in (Get-Item $kept).GetValueNames()) {
        $kind, $where, $value = $entry -split '\|'; $old = (Get-Item $kept).GetValue($entry); $now = Get-Name $kind $where $value
        $new = if ($Undo -or -not $card) { $old } elseif ($kind -eq 'number') { '0' } else { New-Name $old }
        if ($null -eq $now -or "$now" -ceq "$new") { continue }
        try { Set-Name $kind $where $value $new; "$(("$now" -split ';')[-1]) -> $(("$new" -split ';')[-1])" } catch { $failed++; "NOT CHANGED: $now ($($_.Exception.Message))" }
    }
}
if ($Undo) {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    if ($failed -eq 0 -and (Test-Path $kept)) { Remove-Item $kept }
    if (Test-Path $copy) { Remove-Item $copy; Remove-Item $folder -ErrorAction SilentlyContinue }
} elseif ($PSCommandPath -ne $copy) {
    if (-not $card) { 'Turn on "Look like an ordinary PC" in the settings of the VM first, and start the VM again.' }
    New-Item $folder -ItemType Directory -Force | Out-Null; Copy-Item -LiteralPath $PSCommandPath $copy -Force
    Register-ScheduledTask -TaskName $task -Force -User 'NT AUTHORITY\SYSTEM' -Trigger (New-ScheduledTaskTrigger -AtStartup) `
        -Action (New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$copy`"") `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries) | Out-Null
}
if ($failed) { "$failed names could not be changed."; exit 1 }
'Done. Restart Windows to see the names everywhere.'

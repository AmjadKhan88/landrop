# Allow LanDrop through Windows Defender Firewall.
# Run this script from an Administrator PowerShell window.

$ErrorActionPreference = 'Stop'

$principal = New-Object Security.Principal.WindowsPrincipal(
    [Security.Principal.WindowsIdentity]::GetCurrent()
)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Please run this script as Administrator.' -ForegroundColor Red
    exit 1
}

$rules = @(
    @{ Name = 'LanDrop UDP 45454'; Protocol = 'UDP'; Port = 45454 },
    @{ Name = 'LanDrop TCP 45455'; Protocol = 'TCP'; Port = 45455 }
)

foreach ($rule in $rules) {
    if (Get-NetFirewallRule -DisplayName $rule.Name -ErrorAction SilentlyContinue) {
        Remove-NetFirewallRule -DisplayName $rule.Name
    }

    New-NetFirewallRule `
        -DisplayName $rule.Name `
        -Direction Inbound `
        -Protocol $rule.Protocol `
        -LocalPort $rule.Port `
        -Action Allow | Out-Null
}

Write-Host 'LanDrop firewall rules installed successfully.' -ForegroundColor Green
Write-Host 'UDP 45454 (discovery) and TCP 45455 (file transfer) are now allowed.'

# Creates the Hyper-V VM of the persistent `starligner-docker` runner (run as administrator).
# Expects in this folder: noble.img (Ubuntu 24.04 cloud image, checked against SHA256SUMS; the minimal
# image cannot boot on Hyper-V: no disk driver)
# and seed.iso (user-data + network-config, volume label CIDATA). See the README.
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot; $name = 'ci-runner'; $switch = 'ci-runner'

# Each step is skipped when already done, so the script can be run again after a failure.
if (-not (Get-VMSwitch $switch -ErrorAction SilentlyContinue)) {
  New-VMSwitch -Name $switch -SwitchType Internal | Out-Null  # fails now and then; run again
}
if (-not (Get-NetIPAddress -IPAddress 10.77.0.1 -ErrorAction SilentlyContinue)) {
  New-NetIPAddress -IPAddress 10.77.0.1 -PrefixLength 24 -InterfaceAlias "vEthernet ($switch)" | Out-Null
}
if (-not (Get-NetNat $switch -ErrorAction SilentlyContinue)) {
  New-NetNat -Name $switch -InternalIPInterfaceAddressPrefix 10.77.0.0/24 | Out-Null
}
# The VM may reach the internet, never this PC: jobs there are root on the VM. Through the NAT
# its connections to this PC's other addresses arrive from those addresses, so they are blocked too.
# shortcut: those are the addresses of now; run the script again when this PC's LAN address changes.
$own = @('10.77.0.0/24') + (Get-NetIPAddress -AddressFamily IPv4 |
  Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -ne '10.77.0.1' }).IPAddress
Remove-NetFirewallRule -Name ci-runner-block -ErrorAction SilentlyContinue
New-NetFirewallRule -Name ci-runner-block -DisplayName 'ci-runner VM: no access to this PC' `
  -Direction Inbound -RemoteAddress $own -Action Block | Out-Null

if (Get-VM $name -ErrorAction SilentlyContinue) { "VM $name exists: only the firewall rule was updated"; exit }
# qemu-img (from an Alpine container) turns the cloud image into a Hyper-V disk.
docker run --rm -v "${dir}:/w" alpine:3 sh -c 'apk add -q --no-cache qemu-img && qemu-img convert -O vhdx -o subformat=dynamic /w/noble.img /w/ci-runner.vhdx'
if ($LASTEXITCODE) { throw 'disk conversion failed' }
Resize-VHD "$dir\ci-runner.vhdx" -SizeBytes 40GB

New-VM -Name $name -Generation 2 -MemoryStartupBytes 4GB -VHDPath "$dir\ci-runner.vhdx" -SwitchName $switch | Out-Null
Set-VM $name -ProcessorCount 2 -StaticMemory -AutomaticStartAction Start -AutomaticStopAction ShutDown -CheckpointType Disabled
Set-VMFirmware $name -SecureBootTemplate MicrosoftUEFICertificateAuthority
Add-VMDvdDrive $name -Path "$dir\seed.iso"
Start-VM $name

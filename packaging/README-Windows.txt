# LanDrop for Windows 11

This folder is a portable build of LanDrop. It does not need an installer.

## Run it

1. Extract the whole ZIP to a folder (do not run it from inside the ZIP).
2. Double-click `landrop.exe`.
3. Allow LanDrop through Windows Defender Firewall when Windows asks.

## If nearby devices are not detected

Run PowerShell as Administrator in this folder and execute:

```powershell
powershell -ExecutionPolicy Bypass -File .\allow-firewall.ps1
```

This opens the two ports LanDrop uses:

- UDP 45454 for automatic device discovery
- TCP 45455 for file transfers

Both devices must be connected to the same Wi-Fi network or Android Mobile Hotspot.

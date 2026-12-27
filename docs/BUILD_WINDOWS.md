# Windows Build & Sideload Guide (`Garmin_HRM_Mobility`)

## Prerequisites
- **Garmin Connect IQ SDK `9.2.0`** installed via Connect IQ SDK Manager (`fr965` device downloaded).
- **Developer RSA Key:** `C:\Users\daves\developer_key`.
- **Node.js** and **Python 3 (`Pillow`)** for static verification and BMFont generation.

## Commands

```powershell
Set-Location C:\Garmin_HRM_Mobility
$sdk = (Get-ChildItem "$env:APPDATA\Garmin\ConnectIQ\Sdks\connectiq-sdk-win-9.2.0*" | Select-Object -First 1).FullName + "\bin"

# 1. Static & BMFont safety audit
node .\tools\check_mobility.js

# 2. Compile & execute FR965 simulator unit tests
& "$sdk\monkeyc.bat" -f .\monkey-tests.jungle -d fr965 -o .\bin\Garmin_HRM_Mobility_tests.prg -y C:\Users\daves\developer_key --unit-test -w
Start-Process "$sdk\simulator.exe" -WindowStyle Minimized
Start-Sleep -Seconds 3
& "$sdk\monkeydo.bat" .\bin\Garmin_HRM_Mobility_tests.prg fr965 /t
Stop-Process -Name simulator -Force

# 3. Compile optimized release .prg
& "$sdk\monkeyc.bat" -f .\monkey.jungle -d fr965 -o .\bin\Garmin_HRM_Mobility.prg -y C:\Users\daves\developer_key -r -O 2p -w
Copy-Item .\bin\Garmin_HRM_Mobility.prg .\source\Garmin_HRM_Mobility.prg -Force
```

## Sideloading to Forerunner 965
1. Connect Forerunner 965 to Windows PC via USB cable.
2. Copy `C:\Garmin_HRM_Mobility\bin\Garmin_HRM_Mobility.prg` into `This PC\Forerunner 965\Internal Storage\GARMIN\APPS\`.
3. Unplug the watch; open the Activities / Apps list (`START` button) and select **Mobility HRM**.

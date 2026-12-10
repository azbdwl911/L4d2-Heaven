if ([Environment]::Is64BitProcess) {
    & "$env:WINDIR\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -File $MyInvocation.MyCommand.Path
    exit
}

$win32 = @"
using System;
using System.Runtime.InteropServices;

public class Memory {
    [DllImport("kernel32.dll")]
    public static extern IntPtr OpenProcess(int dwDesiredAccess, bool bInheritHandle, int dwProcessId);

    [DllImport("kernel32.dll")]
    public static extern bool VirtualProtectEx(IntPtr hProcess, IntPtr lpAddress, UIntPtr dwSize, uint flNewProtect, out uint lpflOldProtect);

    [DllImport("kernel32.dll")]
    public static extern bool WriteProcessMemory(IntPtr hProcess, IntPtr lpAddress, byte[] lpBuffer, uint nSize, out IntPtr lpNumberOfBytesWritten);

    [DllImport("kernel32.dll")]
    public static extern bool ReadProcessMemory(IntPtr hProcess, IntPtr lpBaseAddress, byte[] lpBuffer, uint nSize, out int lpNumberOfBytesRead);

    [DllImport("kernel32.dll")]
    public static extern bool CloseHandle(IntPtr hObject);

    [DllImport("psapi.dll", SetLastError = true)]
    public static extern bool EnumProcessModulesEx(IntPtr hProcess, [Out] IntPtr[] lphModule, uint cb, out uint lpcbNeeded, uint dwFilterFlag);

    [DllImport("psapi.dll", CharSet = CharSet.Auto, SetLastError = true)]
    public static extern uint GetModuleBaseName(IntPtr hProcess, IntPtr hModule, System.Text.StringBuilder lpBaseName, uint nSize);

    public static int FindPattern(byte[] buffer, int[] pattern, int startIndex = 0) {
        int patternLength = pattern.Length;
        int bufferLength = buffer.Length;
        for (int i = startIndex; i <= bufferLength - patternLength; i++) {
            bool found = true;
            for (int j = 0; j < patternLength; j++) {
                if (pattern[j] != -1 && pattern[j] != buffer[i + j]) {
                    found = false;
                    break;
                }
            }
            if (found) return i;
        }
        return -1;
    }
}
"@

Add-Type -TypeDefinition $win32

function Get-ModuleBaseAddress($hProcess, $moduleName) {
    $hMods = New-Object IntPtr[] 1024
    $cbNeeded = 0
    if ([Memory]::EnumProcessModulesEx($hProcess, $hMods, [uint32]($hMods.Length * [IntPtr]::Size), [ref]$cbNeeded, 0x03)) {
        $count = $cbNeeded / [IntPtr]::Size
        for ($i = 0; $i -lt $count; $i++) {
            $sb = New-Object System.Text.StringBuilder 256
            [Memory]::GetModuleBaseName($hProcess, $hMods[$i], $sb, $sb.Capacity) | Out-Null
            if ($sb.ToString() -ieq $moduleName) {
                return $hMods[$i]
            }
        }
    }
    return [IntPtr]::Zero
}

function Patch-Memory($hProc, $address, [byte[]]$buffer, $label) {
    $oldProt = 0
    $written = [IntPtr]::Zero
    $pageSize = 0x1000
    $alignedAddr = [IntPtr]($address.ToInt64() - ($address.ToInt64() % $pageSize))
    $p1 = [Memory]::VirtualProtectEx($hProc, $alignedAddr, [UIntPtr]::new($pageSize), 0x40, [ref]$oldProt)
    $p2 = [Memory]::WriteProcessMemory($hProc, $address, $buffer, [uint32]$buffer.Length, [ref]$written)
    if ($p1 -and $p2) {
        Write-Host "[+] Patched $label" -ForegroundColor Green
    } else {
        Write-Host "[-] Failed to patch $label (VP:$p1 WM:$p2)" -ForegroundColor Red
    }
}

try {
    $proc = Get-Process -Name "left4dead2" -ErrorAction Stop
    Write-Host "[+] Process left4dead2 found (PID: $($proc.Id))" -ForegroundColor Green

    $hProc = [Memory]::OpenProcess(0x001F0FFF, $false, $proc.Id)
    if ($hProc -eq [IntPtr]::Zero) {
        Write-Host "[-] Failed to open process handle. Run PowerShell as Administrator." -ForegroundColor Red
        exit
    }

    Write-Host "[+] Process handle opened" -ForegroundColor Green

    $clientBase = Get-ModuleBaseAddress $hProc "materialsystem.dll"
    if ($clientBase -eq [IntPtr]::Zero) {
        Write-Host "[-] materialsystem.dll not found" -ForegroundColor Red
        [Memory]::CloseHandle($hProc) | Out-Null
        exit
    }
    Write-Host "[+] materialsystem.dll base: 0x$($clientBase.ToString('X'))" -ForegroundColor Green

    $moduleSize = $proc.Modules | Where-Object { $_.ModuleName -ieq "materialsystem.dll" } | Select-Object -First 1
    $moduleSize = if ($moduleSize -and $moduleSize.ModuleMemorySize -gt 0) { $moduleSize.ModuleMemorySize } else { 0x1000000 }

    $sig = "6A 20 50 E8 ? ? ? ? 83 C4 14 8D 5D ? F3 0F 10 45 ? DD 45 ? F3 0F 11 46 2C E8 ? ? ? ? F7 46 14 00 10 00 00 89 46 30"
    $tokens = $sig.Split(' ')
    $patternBytes = New-Object int[] $tokens.Length
    for ($k = 0; $k -lt $tokens.Length; $k++) {
        if ($tokens[$k] -eq "?") { $patternBytes[$k] = -1 } else { $patternBytes[$k] = [Convert]::ToByte($tokens[$k], 16) }
    }

    $buf = New-Object byte[] $moduleSize
    $read = 0
    $null = [Memory]::ReadProcessMemory($hProc, $clientBase, $buf, $moduleSize, [ref]$read)

    $matchIndex = [Memory]::FindPattern($buf, $patternBytes)
    if ($matchIndex -ge 0) {
        $match = [IntPtr]($clientBase.ToInt64() + $matchIndex)
        Write-Host "[+] Pattern found at: 0x$($match.ToString('X'))" -ForegroundColor Green
        $readBuf = New-Object byte[] 4
        $read = 0
        $null = [Memory]::ReadProcessMemory($hProc, [IntPtr]($match.ToInt64() - 0x1C), $readBuf, 4, [ref]$read)
        $esiOffset = [BitConverter]::ToInt32($readBuf, 0)
        $targetAddr = [IntPtr]($esiOffset + 0x30)
    } else {
        Write-Host "[-] Pattern not found, using fallback" -ForegroundColor Yellow
        $targetAddr = [IntPtr]($clientBase.ToInt64() + 0xFF3F8)
    }

    if ($targetAddr.ToInt64() -lt $clientBase.ToInt64() -or $targetAddr.ToInt64() -ge ($clientBase.ToInt64() + $moduleSize)) {
        Write-Host "[-] Computed target outside module, using fallback" -ForegroundColor Yellow
        $targetAddr = [IntPtr]($clientBase.ToInt64() + 0xFF3F8)
    }

    Write-Host "[+] Target address: 0x$($targetAddr.ToString('X'))" -ForegroundColor Green

    $readBuf2 = New-Object byte[] 4
    $read = 0
    $null = [Memory]::ReadProcessMemory($hProc, $targetAddr, $readBuf2, 4, [ref]$read)
    $val = [BitConverter]::ToInt32($readBuf2, 0)
    Write-Host "[*] Current value: $val" -ForegroundColor Cyan

    $newVal = if ($val -eq 0) { 1 } else { 0 }
    $newBytes = [BitConverter]::GetBytes($newVal)

    Patch-Memory $hProc $targetAddr $newBytes "toggle"

    [Memory]::CloseHandle($hProc) | Out-Null
} catch {
    Write-Host "[-] Error: $_" -ForegroundColor Red
}
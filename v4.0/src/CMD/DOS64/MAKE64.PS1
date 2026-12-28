# MAKE64.PS1 - the part of DOS64 that needs a 64-bit MASM. Runs on Windows, not on DOS.
#
#   MAKE64.PS1 -Masm C:\path\to\masm                    makes CORE64.INC from CORE64.ASM
#   MAKE64.PS1 -Masm C:\path\to\masm -Stub DOS64.EXE -Out C:\path
#                                                       also makes the sample 64-bit programs
#
# -Masm is the folder with ML64.EXE and LINK.EXE from Microsoft's current build tools.
# The samples get DOS64.EXE as their DOS stub, so they run directly from the DOS prompt.
param(
    [Parameter(Mandatory = $true)][string]$Masm,
    [string]$Stub,
    [string]$Out = $PSScriptRoot
)
$ErrorActionPreference = 'Stop'
$ml64 = Join-Path $Masm 'ml64.exe'
$link = Join-Path $Masm 'link.exe'
$tmp  = Join-Path ([IO.Path]::GetTempPath()) ('dos64-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null

function Invoke-Tool([string]$Exe, [string[]]$Arguments) {
    $text = & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$(Split-Path $Exe -Leaf) failed:`n$($text -join "`n")" }
}

try {
    # CORE64.ASM -> flat code -> DB lines for MASM 5.10
    Invoke-Tool $ml64 @('/nologo', '/c', "/Fo$tmp\core64.obj", "$PSScriptRoot\CORE64.ASM")
    Invoke-Tool $link @('/nologo', '/dll', '/noentry', '/nodefaultlib', "/out:$tmp\core64.dll", "$tmp\core64.obj")
    $pe = [IO.File]::ReadAllBytes("$tmp\core64.dll")
    $h  = [BitConverter]::ToInt32($pe, 0x3C)
    if ([BitConverter]::ToInt32($pe, $h + 24 + 112 + 44) -ne 0) { throw 'CORE64.ASM contains an absolute address, so it could not run where DOS loads it.' }
    $n = [BitConverter]::ToUInt16($pe, $h + 6)
    $code = $null
    for ($i = 0; $i -lt $n; $i++) {
        $s = $h + 24 + 240 + 40 * $i
        if ([Text.Encoding]::ASCII.GetString($pe, $s, 5) -eq '.text') {
            $size = [BitConverter]::ToInt32($pe, $s + 8)
            $raw  = [BitConverter]::ToInt32($pe, $s + 16)
            if ($raw -lt $size) { throw 'CORE64.ASM has uninitialized data; use DUP (0).' }
            $code = New-Object byte[] $size
            [Array]::Copy($pe, [BitConverter]::ToInt32($pe, $s + 20), $code, 0, $size)
        }
    }
    if (-not $code) { throw 'No code in core64.dll.' }

    $lines = New-Object Collections.Generic.List[string]
    $lines.Add(';	CORE64.INC - made from CORE64.ASM by MAKE64.PS1. Do not edit.')
    for ($i = 0; $i -lt $code.Length; $i += 16) {
        $part = $code[$i..([Math]::Min($i + 15, $code.Length - 1))]
        $lines.Add("`tDB`t" + (($part | ForEach-Object { '0{0:X2}H' -f $_ }) -join ','))
    }
    [IO.File]::WriteAllText("$PSScriptRoot\CORE64.INC", ($lines -join "`r`n") + "`r`n", [Text.Encoding]::ASCII)
    "CORE64.INC: $($code.Length) bytes of 64-bit code"

    if ($Stub) {
        $Stub = (Resolve-Path $Stub).Path
        foreach ($name in 'HELLO64', 'TEST64') {
            Invoke-Tool $ml64 @('/nologo', '/c', "/I$PSScriptRoot", "/Fo$tmp\$name.obj", "$PSScriptRoot\$name.ASM")
            Invoke-Tool $link @('/nologo', '/subsystem:native', '/entry:main', '/nodefaultlib', "/stub:$Stub", "/out:$Out\$name.EXE", "$tmp\$name.obj")
            "$name.EXE: $((Get-Item "$Out\$name.EXE").Length) bytes"
        }
    }
}
finally { Remove-Item $tmp -Recurse -Force }

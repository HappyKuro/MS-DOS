# MAKEUEFI.PS1 - makes BOOTX64.EFI, the UEFI loader for MS-DOS. Runs on Windows, not on DOS.
#
#   MAKEUEFI.PS1 -Tools C:\path\to\tools -Ubios UBIOS.BIN -Font EGA.CPI -Out BOOTX64.EFI
#
# -Tools is the folder with CL.EXE, ML64.EXE and LINK.EXE from Microsoft's current build
# tools. UBIOS.BIN and EGA.CPI come from the normal DOS build (UEFI and DEV\DISPLAY\EGA).
param(
    [Parameter(Mandatory = $true)][string]$Tools,
    [Parameter(Mandatory = $true)][string]$Ubios,
    [Parameter(Mandatory = $true)][string]$Font,
    [Parameter(Mandatory = $true)][string]$Out
)
$ErrorActionPreference = 'Stop'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('uefi-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null

function Invoke-Tool([string]$Name, [string[]]$Arguments) {
    $text = & (Join-Path $Tools $Name) @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Name failed:`n$($text -join "`n")" }
    $text | Where-Object { $_ -match 'warning' }
}
function Format-Bytes([byte[]]$Bytes, [int]$From, [int]$Count) {
    ($Bytes[$From..($From + $Count - 1)] | ForEach-Object { $_.ToString() }) -join ','
}

try {
    # The 8 x 16 characters of code page 437, from DOS's own font file
    $cpi = [IO.File]::ReadAllBytes((Resolve-Path $Font).Path)
    if ([Text.Encoding]::ASCII.GetString($cpi, 1, 4) -ne 'FONT') { throw "$Font is not a font file." }
    $at = [BitConverter]::ToInt32($cpi, 19)
    $pages = [BitConverter]::ToUInt16($cpi, $at)
    $entry = $at + 2
    $glyphs = 0
    for ($i = 0; $i -lt $pages -and -not $glyphs; $i++) {
        if ([BitConverter]::ToUInt16($cpi, $entry + 16) -eq 437) {
            $info = [BitConverter]::ToInt32($cpi, $entry + 24)
            $f = $info + 6
            for ($k = 0; $k -lt [BitConverter]::ToUInt16($cpi, $info + 2); $k++) {
                if ($cpi[$f] -eq 16 -and $cpi[$f + 1] -eq 8) { $glyphs = $f + 6; break }
                $f += 6 + $cpi[$f] * [BitConverter]::ToUInt16($cpi, $f + 4)
            }
        }
        $entry = [BitConverter]::ToInt32($cpi, $entry + 2)
    }
    if (-not $glyphs) { throw "$Font has no 8 x 16 characters for code page 437." }

    $bin = [IO.File]::ReadAllBytes((Resolve-Path $Ubios).Path)
    if ([Text.Encoding]::ASCII.GetString($bin, 0, 7) -ne 'UBIOS 1' -or $bin.Length -gt 4096) { throw "$Ubios is not the right file." }
    $c = New-Object Text.StringBuilder
    [void]$c.AppendLine("const unsigned int ubios_len = $($bin.Length);")
    [void]$c.AppendLine("const unsigned char ubios_bin[] = {$(Format-Bytes $bin 0 $bin.Length)};")
    [void]$c.AppendLine('const unsigned char font[256][16] = {')
    for ($i = 0; $i -lt 256; $i++) { [void]$c.AppendLine("{$(Format-Bytes $cpi ($glyphs + 16 * $i) 16)},") }
    [void]$c.AppendLine('};')
    [IO.File]::WriteAllText("$tmp\data.c", $c.ToString())

    foreach ($src in "$PSScriptRoot\BOOTX64.C", "$tmp\data.c") {
        $obj = Join-Path $tmp ([IO.Path]::GetFileNameWithoutExtension($src) + '.obj')
        Invoke-Tool 'cl.exe' @('/nologo', '/c', '/TC', '/O1', '/Oi', '/GS-', '/Gs1000000', '/Zl', '/W4', '/WX', "/Fo$obj", $src)
    }
    Invoke-Tool 'ml64.exe' @('/nologo', '/c', "/Fo$tmp\switch64.obj", "$PSScriptRoot\SWITCH64.ASM")
    Invoke-Tool 'link.exe' @('/nologo', '/subsystem:efi_application', '/entry:efi_main', '/nodefaultlib', '/fixed:no', "/out:$tmp\bootx64.efi",
        "$tmp\bootx64.obj", "$tmp\data.obj", "$tmp\switch64.obj")
    Copy-Item "$tmp\bootx64.efi" $Out -Force
    "$(Split-Path $Out -Leaf): $((Get-Item $Out).Length) bytes"
}
finally { Remove-Item $tmp -Recurse -Force }

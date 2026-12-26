param([Parameter(Mandatory)][string]$Iscc)

$ErrorActionPreference = 'Stop'
$version = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'VERSION') -Raw).Trim()
if ($version -notmatch '^\d+\.\d+\.\d+(-beta)?$') { throw 'Versión de Windows inválida.' }
$output = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'output')).Path
$name = "Live-Track-Separator-Windows-$version"
$payload = Join-Path $output ("installer-payload-" + [guid]::NewGuid())
try {
    Expand-Archive -LiteralPath (Join-Path $output "$name.zip") -DestinationPath $payload
    & $Iscc "/DAppVersion=$version" "/DPayload=$payload" "/O$output" "/F$name-Setup" (Join-Path $PSScriptRoot 'installer.iss')
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup no pudo generar el instalador.' }
} finally {
    if (Test-Path -LiteralPath $payload) {
        $resolved = (Resolve-Path -LiteralPath $payload).Path
        if ($resolved.StartsWith($output + '\', [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}

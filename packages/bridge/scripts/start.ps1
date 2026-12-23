#requires -Version 5.1
param(
    [string]$Config = ''
)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)
if ($Config -ne '') {
    & node.exe dist/server.js --config $Config
} else {
    & node.exe dist/server.js
}
exit $LASTEXITCODE

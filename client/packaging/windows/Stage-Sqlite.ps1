# Invoke from any directory after Flutter Windows release build.
$ErrorActionPreference = 'Stop'
$client = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$config = Join-Path $client '.dart_tool/package_config.json'
$release = Join-Path $client 'build/windows/x64/runner/Release'
if (-not (Test-Path -LiteralPath (Join-Path $release 'baroieum.exe'))) {
  throw "Missing x64 release executable. Run flutter build windows --release."
}
$package = (Get-Content -Raw -LiteralPath $config | ConvertFrom-Json).packages |
  Where-Object { $_.name -eq 'sqflite_common_ffi' } | Select-Object -First 1
if ($null -eq $package) { throw 'sqflite_common_ffi package not resolved.' }
$packageDirectory = [Uri]::new([Uri]$config, [string]$package.rootUri).LocalPath
$sqlite = Join-Path $packageDirectory 'lib/src/windows/sqlite3.dll'
if (-not (Test-Path -LiteralPath $sqlite -PathType Leaf)) { throw 'Release SQLite runtime not found.' }
Copy-Item -LiteralPath $sqlite -Destination (Join-Path $release 'sqlite3.dll') -Force

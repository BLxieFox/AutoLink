[CmdletBinding()]
param(
    [string]$BuildRoot = $env:TEMP,
    [string]$RuntimeDir,
    [string]$InstallerCompiler,
    [switch]$RunTests
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ($InstallerCompiler) {
    $InstallerCompiler = (Resolve-Path -LiteralPath $InstallerCompiler).Path
    if (-not $RuntimeDir) { throw 'Pass -RuntimeDir when building the offline installer.' }
}

$workRoot = [IO.Path]::GetFullPath($BuildRoot)
if ($workRoot -match '[^\x20-\x7e]') {
    throw 'Flutter/MSBuild may corrupt non-ASCII paths. Pass -BuildRoot with an ASCII path, e.g. D:\FlutterBuild.'
}
$stage = Join-Path $workRoot ('AutoLink-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $stage -Force | Out-Null
Copy-Item -LiteralPath @((Join-Path $root 'lib'), (Join-Path $root 'test')) -Destination $stage -Recurse
foreach ($name in 'pubspec.yaml','pubspec.lock','analysis_options.yaml','.metadata') {
    Copy-Item -LiteralPath (Join-Path $root $name) -Destination $stage
}
# Avoid copying Flutter's generated Windows engine and absolute cache paths.
& robocopy.exe (Join-Path $root 'windows') (Join-Path $stage 'windows') /E /XD ephemeral /NFL /NDL /NJH /NJS /NP
if ($LASTEXITCODE -ge 8) { throw "Could not stage Windows sources (robocopy exit $LASTEXITCODE)." }

Push-Location -LiteralPath $stage
try {
    & flutter pub get
    if ($LASTEXITCODE -ne 0) { throw 'flutter pub get failed.' }
    if ($RunTests) {
        & flutter analyze --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'flutter analyze failed.' }
        & flutter test --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'flutter test failed.' }
    }
    & flutter build windows --release --no-pub
    if ($LASTEXITCODE -ne 0) { throw 'flutter build failed.' }
} finally { Pop-Location }

$release = Join-Path $stage 'build\windows\x64\runner\Release'
$bundle = Join-Path $stage 'AutoLink-Windows-x64'
Copy-Item -LiteralPath $release -Destination $bundle -Recurse
if ($RuntimeDir) {
    foreach ($file in 'msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll') {
        Copy-Item -LiteralPath (Join-Path $RuntimeDir $file) -Destination $bundle
    }
}
foreach ($document in 'README.md', 'LICENSE', 'THIRD_PARTY_NOTICES.txt') {
    Copy-Item -LiteralPath (Join-Path $root $document) -Destination $bundle
}
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Path $dist -Force | Out-Null
$archive = Join-Path $stage 'AutoLink-Windows-x64.zip'
Compress-Archive -LiteralPath $bundle -DestinationPath $archive -CompressionLevel Optimal
Copy-Item -LiteralPath $archive -Destination $dist -Force
if ($InstallerCompiler) {
    $versionMatch = Select-String -LiteralPath (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$'
    if (-not $versionMatch) { throw 'Expected a version in the form MAJOR.MINOR.PATCH+BUILD.' }
    $appVersion = $versionMatch.Matches[0].Groups[1].Value
    $fileVersion = "$appVersion.$($versionMatch.Matches[0].Groups[2].Value)"
    $setupName = "AutoLink-Setup-$appVersion-Windows-x64.exe"
    $installerSource = Join-Path $root 'installer\AutoLink.iss'
    & $InstallerCompiler "/DBundleDir=$bundle" "/DBuildVersion=$appVersion" "/DFileVersion=$fileVersion" "/DSetupOutputDir=$stage" $installerSource
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup compilation failed.' }
    $setup = Join-Path $stage $setupName
    Copy-Item -LiteralPath $setup -Destination $dist -Force
    $hash = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant()
    Set-Content -LiteralPath (Join-Path $dist "$setupName.sha256") -Value "$hash  $setupName" -Encoding ascii
    # A stable URL for clients sharing an exhausted GitHub API quota.
    $metadata = [ordered]@{
        tag_name = "v$appVersion"
        draft = $false
        prerelease = $false
        assets = @([ordered]@{
            name = $setupName
            size = (Get-Item -LiteralPath $setup).Length
            state = 'uploaded'
            digest = "sha256:$hash"
        })
    }
    $metadata | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dist 'AutoLink-update.json') -Encoding ascii
    Write-Host "Windows installer: $(Join-Path $dist $setupName)"
}
Write-Host "Release archive: $(Join-Path $dist 'AutoLink-Windows-x64.zip')"
Write-Host "Build staging directory: $stage"

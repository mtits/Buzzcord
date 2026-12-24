# Builds Buzzcord.exe with the C# compiler that ships with Windows (.NET Framework 4.8).
# No SDK or Visual Studio needed.
#   powershell -ExecutionPolicy Bypass -File build.ps1 [-Test] [-Live] [-Ui] [-Sign] [-Package]
# -Sign code-signs the exe (tools\signing.ps1, configured by signing.json; see SIGNING.md).
# A signed exe runs directly, without PowerShell, and Smart App Control lets it through.
# -Package zips the exe, its libraries and the license files into dist\ for a release.
# -Test runs the offline self-test; -Live adds checks that talk to Discord without signing in;
# -Ui renders the windows with made-up data into bin\ui\*.png; add -Dpi to render them the way
# this screen's scale setting shows them (into bin\ui-dpi), to check high-DPI layout.
# -Out builds somewhere else (e.g. while Buzzcord.exe is running and locked).
param([switch]$Test, [switch]$Live, [switch]$Ui, [switch]$Sign, [switch]$Package, [switch]$Dpi, [int]$TextSize, [string]$Out)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw 'The .NET Framework 4.x C# compiler was not found.' }

$bin = Join-Path $root 'bin'
$icon = Join-Path $root 'assets\Buzzcord.ico'
New-Item -ItemType Directory -Force $bin, (Join-Path $root 'assets') | Out-Null
$sources = Get-ChildItem (Join-Path $root 'src') -Filter *.cs -Recurse | ForEach-Object { $_.FullName }
$common = @('/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001', '/nowarn:1998',
            '/reference:System.dll', '/reference:System.Core.dll', '/reference:System.Drawing.dll', '/reference:System.Numerics.dll',
            '/reference:System.IO.Compression.dll',
            # The donate window's QR codes live inside the exe.
            "/resource:$(Join-Path $root 'assets\donate\gcash.png'),Buzzcord.Donate.gcash.png",
            "/resource:$(Join-Path $root 'assets\donate\bank.png'),Buzzcord.Donate.bank.png",
            '/reference:System.Windows.Forms.dll', '/reference:System.Net.Http.dll', '/reference:System.Security.dll',
            "/reference:$(Join-Path $root 'lib\Microsoft.Web.WebView2.Core.dll')", "/reference:$(Join-Path $root 'lib\Microsoft.Web.WebView2.WinForms.dll')",
            "/reference:$(Join-Path $root 'lib\Concentus.dll')", '/reference:System.Runtime.dll',
            "/win32manifest:$(Join-Path $root 'src\app.manifest')")

# The modern layout's page (ui\) lives inside the exe too, so the updater needs nothing new.
# dev.html and dev-mock.js are only for trying the page in a browser.
foreach ($f in Get-ChildItem (Join-Path $root 'ui') -File | Where-Object { $_.Name -notlike 'dev*' }) {
    $common += "/resource:$($f.FullName),Buzzcord.ui.$($f.Name)"
}

function Compile($out, $extra) {
    & $csc @common @extra "/out:$out" @sources
    if ($LASTEXITCODE -ne 0) { throw "Compile failed ($LASTEXITCODE)" }
}

# Smart App Control blocks unsigned .exe files, so helper runs load the exe in-process instead.
function Invoke-Exe($path, [string[]]$arguments) {
    $asm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($path))
    return $asm.EntryPoint.Invoke($null, (, $arguments))
}

# The icon is drawn by the app itself; make it on the first build.
if (-not (Test-Path $icon)) {
    $tmp = Join-Path $bin 'iconexport.exe'
    Compile $tmp @()
    [void](Invoke-Exe $tmp @('--export-icon', $icon))
    Remove-Item $tmp
}

# Microsoft's WebView2 libraries (for the captcha window) live beside the exe.
# Concentus goes in bin\voice, where Windows won't load it from disk by itself: Buzzcord loads it
# from memory instead (it isn't code-signed, and Smart App Control blocks unsigned DLLs).
New-Item -ItemType Directory -Force (Join-Path $bin 'voice') | Out-Null
$stray = Join-Path $bin 'Concentus.dll'
if (Test-Path $stray) { Remove-Item $stray -Force }
foreach ($dll in Get-ChildItem (Join-Path $root 'lib') -Filter *.dll) {
    $dest = if ($dll.Name -eq 'Concentus.dll') { Join-Path $bin 'voice\Concentus.dll' } else { Join-Path $bin $dll.Name }
    # A running Buzzcord keeps these loaded; they rarely change, so skip identical copies.
    if ((Test-Path $dest) -and (Get-FileHash $dest).Hash -eq (Get-FileHash $dll.FullName).Hash) { continue }
    Copy-Item $dll.FullName $dest -Force
}
$env:BUZZCORD_HOME = $root

$exe = if ($Out) { $Out } else { Join-Path $bin 'Buzzcord.exe' }
Compile $exe @("/win32icon:$icon")
Write-Host "Built $exe ($([math]::Round((Get-Item $exe).Length / 1KB)) KB)"

if ($Sign) {
    . (Join-Path $root 'tools\signing.ps1')
    Invoke-CodeSigning -File $exe -ConfigPath (Join-Path $root 'signing.json') -ToolsDir (Join-Path $root 'tools\signing')
}

if ($Test -or $Live -or $Ui) {
    $report = Join-Path $bin 'selftest.txt'
    $a = @('--selftest', $report)
    if ($Live) { $a += '--live' }
    $uiName = $(if ($Dpi) { 'ui-dpi' } else { 'ui' }) + $(if ($TextSize) { "-text$TextSize" } else { '' })
    if ($Ui) { $a += @('--ui', (Join-Path $bin $uiName)) }
    if ($Dpi) { $a += '--dpi' }
    if ($TextSize) { $a += @('--text', "$TextSize") }   # Options > Text size, in percent
    # The exe itself where Windows allows it, as people run it; inside PowerShell it can't share a screen.
    try {
        $p = Start-Process $exe -ArgumentList ($a | ForEach-Object { if ($_ -match ' ') { "`"$_`"" } else { $_ } }) -PassThru
        [void]$p.Handle   # or ExitCode stays empty
        $p.WaitForExit()
        $code = $p.ExitCode
    }
    catch { $code = Invoke-Exe $exe $a }
    Get-Content $report
    if ($code -ne 0) { throw 'Self-test failed' }
}

if ($Package) {
    # Flat layout: the exe finds its libraries beside it (and Concentus in voice\).
    $version = (Get-Item $exe).VersionInfo.ProductVersion
    $dist = Join-Path $root 'dist'
    $stage = Join-Path $dist "Buzzcord-$version"
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory -Force (Join-Path $stage 'voice') | Out-Null
    Copy-Item $exe (Join-Path $stage 'Buzzcord.exe')
    foreach ($dll in Get-ChildItem (Join-Path $root 'lib') -Filter *.dll) {
        $dest = if ($dll.Name -eq 'Concentus.dll') { Join-Path $stage 'voice' } else { $stage }
        Copy-Item $dll.FullName $dest
    }
    Copy-Item (Join-Path $root 'LICENSE') (Join-Path $stage 'LICENSE.txt')
    Copy-Item (Join-Path $root 'THIRD-PARTY-NOTICES.md') (Join-Path $stage 'THIRD-PARTY-NOTICES.txt')
    Copy-Item (Join-Path $root 'assets\README.txt') (Join-Path $stage 'README.txt')
    $zip = Join-Path $dist "Buzzcord-$version-windows.zip"
    if (Test-Path $zip) { Remove-Item $zip -Force }
    # Entries are named by hand with forward slashes: PowerShell 5's zip helpers write backslashes,
    # which non-Windows unzip tools treat as part of the file name.
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($f in Get-ChildItem $stage -Recurse -File) {
            $name = $f.FullName.Substring($stage.Length + 1).Replace('\', '/')
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $f.FullName, $name, [IO.Compression.CompressionLevel]::Optimal)
        }
    }
    finally { $archive.Dispose() }
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    Set-Content -Encoding ASCII "$zip.sha256" "$hash  $(Split-Path $zip -Leaf)"
    $signed = (Get-AuthenticodeSignature $exe).Status -eq 'Valid'
    Write-Host "Packaged $zip ($([math]::Round((Get-Item $zip).Length / 1KB)) KB, SHA-256 $hash)"
    if (-not $signed) { Write-Warning 'Buzzcord.exe is not signed: Smart App Control will block it. Build with -Sign for a release.' }
}

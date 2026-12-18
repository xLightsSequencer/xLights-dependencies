# install_python.ps1 - the Windows Python xLights embeds, the analog of
# install_python.sh. Downloaded, not built. PYTHON_VERSION at the repo root is
# the pin both legs read; each download is checked against its sha256.
#
#   python\include   headers           } from the NuGet package "python"
#   python\libs      import libraries  }
#   python\runtime   python3XY.dll, python3.dll, the stdlib zip, the extension
#                    modules (*.pyd) and the DLLs they load, and LICENSE.txt,
#                    from the embeddable zip. python.exe, the ._pth file and
#                    the VC runtime are left out: xLights sets the module
#                    search path itself and its installer ships the runtime.

. "$PSScriptRoot\..\env.ps1"

$pin = Read-PythonPin
$work = Join-Path $PSScriptRoot 'python-win'
$dest = Join-Path $XL_DEPS_DIR 'python'
Remove-Item -Recurse -Force $work, $dest -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $work | Out-Null

function Get-Pinned([string]$url, [string]$file, [string]$sha256) {
    Write-Host "==> $url" -ForegroundColor Cyan
    $out = Join-Path $work $file
    $ProgressPreference = 'SilentlyContinue'
    try {
        Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing
    } catch {
        throw "install_python: download failed for $url : $($_.Exception.Message)"
    }
    $actual = (Get-FileHash -Algorithm SHA256 $out).Hash.ToLowerInvariant()
    if ($actual -ne $sha256.ToLowerInvariant()) {
        throw "install_python: sha256 mismatch for ${file}: got $actual, PYTHON_VERSION pins $sha256"
    }
    return $out
}

$v = $pin.version
$nupkg = Get-Pinned "https://api.nuget.org/v3-flatcontainer/python/$v/python.$v.nupkg" "python.$v.zip" $pin.nuget_sha256
$embed = Get-Pinned "https://www.python.org/ftp/python/$v/python-$v-embed-amd64.zip" "python-$v-embed-amd64.zip" $pin.embed_sha256

$nugetDir = Join-Path $work 'nuget'
$embedDir = Join-Path $work 'embed'
New-Item -ItemType Directory -Force -Path $nugetDir, $embedDir | Out-Null
Invoke-Checked tar -x -f $nupkg -C $nugetDir 'tools/include' 'tools/libs'
Invoke-Checked tar -x -f $embed -C $embedDir

$xy = $pin.minor -replace '\.', ''
foreach ($f in @((Join-Path $nugetDir 'tools\include\Python.h'), (Join-Path $nugetDir "tools\libs\python$xy.lib"),
                 (Join-Path $embedDir "python$xy.dll"), (Join-Path $embedDir "python$xy.zip"))) {
    if (-not (Test-Path $f)) { throw "install_python: $f is missing from the Python $v downloads" }
}

New-Item -ItemType Directory -Force -Path $dest | Out-Null
Copy-Item (Join-Path $nugetDir 'tools\include') (Join-Path $dest 'include') -Recurse
Copy-Item (Join-Path $nugetDir 'tools\libs') (Join-Path $dest 'libs') -Recurse
$runtime = Join-Path $dest 'runtime'
New-Item -ItemType Directory -Force -Path $runtime | Out-Null
foreach ($pattern in @('python3*.dll', 'python3*.zip', '*.pyd', 'lib*.dll', 'sqlite3.dll', 'LICENSE.txt')) {
    Get-ChildItem -Path $embedDir -Filter $pattern -File | Copy-Item -Destination $runtime
}
Set-Content -Path (Join-Path $dest '.python_version') -Value $v -Encoding Ascii

Remove-Item -Recurse -Force $work
Write-Host "==> Python $v staged in $dest" -ForegroundColor Green

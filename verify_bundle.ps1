<#
verify_bundle.ps1 - prove the Windows bundle is actually USABLE, not just built.

The macOS counterpart exists because that bundle bakes absolute build-machine
paths into its dylibs. Windows import libraries reference DLLs by name rather
than by path, so the same failure is unlikely here - but "unlikely" is not
"checked", and the cost of finding out from a developer instead of from CI is
high.

RELOCATION IS THE POINT: everything runs against a COPY at a different path,
because a bundle inspected where it was built cannot fail this test.

Usage: verify_bundle.ps1 [-Bundle <path>]   (default: this repo)
#>
[CmdletBinding()]
param([string]$Bundle = "")

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\env.ps1"

if (-not $Bundle) { $Bundle = $PSScriptRoot }
# Deliberately NOT the temp directory: this writes and then EXECUTES a test
# binary, which application-control policies on some machines block outright.
# A sibling directory is still a different path from the bundle root, so the
# relocation property being tested is unchanged.
$reloc = Join-Path $PSScriptRoot ".verify-reloc-$PID"
$failures = @()

Write-Host "==> Relocating bundle for verification" -ForegroundColor Cyan
Write-Host "    from: $Bundle"
Write-Host "    to:   $reloc"
Remove-Item -Recurse -Force $reloc -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $reloc | Out-Null
foreach ($d in @('lib', 'libdbg', 'include', 'bin', 'wxWidgets', 'python')) {
    $src = Join-Path $Bundle $d
    if (Test-Path $src) { Copy-Item $src $reloc -Recurse -Force }
}

# --- 1. absolute build paths in shipped text files --------------------------
Write-Host "==> Checking text files for a baked-in build prefix" -ForegroundColor Cyan
$escaped = [regex]::Escape($Bundle)
$leaks = @()
foreach ($f in (Get-ChildItem $reloc -Recurse -Include '*.cmake', '*.pc', '*.props', '*.config' -File -ErrorAction SilentlyContinue)) {
    $t = Get-Content $f.FullName -Raw -ErrorAction SilentlyContinue
    if ($t -and ($t -match $escaped -or $t -match 'D:\\a\\xLights')) { $leaks += $f.FullName.Substring($reloc.Length + 1) }
}
if ($leaks.Count -gt 0) {
    $leaks | ForEach-Object { Write-Host "    EMBEDS BUILD PATH: $_" -ForegroundColor Red }
    $failures += "$($leaks.Count) file(s) embedding a build path"
} else {
    Write-Host "    OK - no build prefix in shipped text files" -ForegroundColor DarkGray
}

# --- 2. link AND RUN against the relocated bundle ---------------------------
# Linking alone would not catch a DLL that cannot be loaded, so the smoke test
# calls into FFmpeg (a DLL) and lua/zstd/mbedtls (static) and is executed.
Write-Host "==> Linking and running a smoke test against the relocated bundle" -ForegroundColor Cyan
$required = @('lib\avcodec.lib', 'lib\avformat.lib', 'lib\lua.lib', 'lib\libzstd_static_VS.lib', 'lib\minizip.lib', 'lib\xlsxwriter.lib',
              'lib\mbedtls.lib', 'lib\mbedx509.lib', 'lib\mbedcrypto.lib')
$missing = @($required | Where-Object { -not (Test-Path (Join-Path $reloc $_)) })
if ($missing.Count -gt 0) {
    Write-Host "    SKIPPED - bundle missing: $($missing -join ', ')" -ForegroundColor Red
    $failures += "bundle missing libraries: $($missing -join ', ')"
} else {
    $smoke = Join-Path $reloc 'smoke.cpp'
    @'
#include <cstdio>
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <lua.h>
#include <lauxlib.h>
#include <minizip/unzip.h>
#include <xlsxwriter.h>
}
#include <zstd.h>
#include <cstring>
#include <mbedtls/version.h>
#include <mbedtls/md.h>
#include <mbedtls/ssl.h>
int main() {
    unsigned c = avcodec_version(), f = avformat_version();
    lua_State* L = luaL_newstate();
    if (!L) { printf("lua init failed\n"); return 1; }
    lua_close(L);
    // Opening a non-zip must fail; the point is that the call links and runs.
    unzFile uf = unzOpen("definitely-not-a-zip");
    if (uf) { unzClose(uf); printf("minizip opened a non-zip\n"); return 1; }
    // libxlsxwriter now takes its zip half from minizip rather than its own
    // vendored copy, so link both and make sure the pair actually resolves.
    lxw_workbook* wb = workbook_new("verify.xlsx");
    if (!wb) { printf("xlsxwriter init failed\n"); return 1; }
    workbook_close(wb);
    // Mbed TLS: a known-answer SHA-256 through the md layer (mbedcrypto), and
    // an ssl config init/free so mbedtls.lib and mbedx509.lib must resolve too.
    static const unsigned char want[32] = {
        0xba,0x78,0x16,0xbf,0x8f,0x01,0xcf,0xea,0x41,0x41,0x40,0xde,0x5d,0xae,0x22,0x23,
        0xb0,0x03,0x61,0xa3,0x96,0x17,0x7a,0x9c,0xb4,0x10,0xff,0x61,0xf2,0x00,0x15,0xad };
    unsigned char got[32];
    const mbedtls_md_info_t* md = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    if (!md || mbedtls_md(md, (const unsigned char*)"abc", 3, got) != 0 || memcmp(got, want, 32) != 0) {
        printf("mbedtls SHA-256(\"abc\") mismatch\n"); return 1;
    }
    mbedtls_ssl_config conf;
    mbedtls_ssl_config_init(&conf);
    if (mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                    MBEDTLS_SSL_PRESET_DEFAULT) != 0) {
        printf("mbedtls ssl config failed\n"); return 1;
    }
    mbedtls_ssl_config_free(&conf);
    char mbv[18];
    mbedtls_version_get_string(mbv);
    printf("avcodec=%u.%u avformat=%u.%u zstd=%s lua=ok minizip=ok xlsxwriter=ok mbedtls=%s\n",
           c >> 16, (c >> 8) & 0xff, f >> 16, (f >> 8) & 0xff, ZSTD_versionString(), mbv);
    return 0;
}
'@ | Set-Content -Encoding Ascii $smoke

    Push-Location $reloc
    try {
        $clArgs = @('/nologo', '/std:c++17', '/EHsc', '/MD', "/I$reloc\include",
                    'smoke.cpp', '/Fe:smoke.exe', '/link', "/LIBPATH:$reloc\lib",
                    'avcodec.lib', 'avformat.lib', 'avutil.lib', 'lua.lib',
                    'libzstd_static_VS.lib', 'minizip.lib', 'xlsxwriter.lib', 'zlib.lib',
                    'mbedtls.lib', 'mbedx509.lib', 'mbedcrypto.lib', 'bcrypt.lib')
        & cl @clArgs 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "    LINK FAILED (cl exit $LASTEXITCODE)" -ForegroundColor Red
            & cl @clArgs 2>&1 | Select-Object -Last 12 | ForEach-Object { Write-Host "      $_" }
            $failures += 'smoke test did not link'
        } else {
            # The FFmpeg DLLs live in bin/; put it on PATH so the loader finds
            # them. A missing DLL surfaces here as a startup failure, which is
            # exactly the class of breakage this test is for.
            $env:PATH = "$reloc\bin;$env:PATH"
            $out = & "$reloc\smoke.exe" 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "    OK - $out" -ForegroundColor Green
            } else {
                Write-Host "    RAN BUT FAILED (exit $LASTEXITCODE): $out" -ForegroundColor Red
                $failures += 'smoke test did not run'
            }
        }
    } finally { Pop-Location }
}

# --- 3. ispc runs from the relocated bundle and is the pinned version --------
# xLights compiles its .ispc kernels with this copy instead of installing its
# own, so a missing exe or a stale one would surface as a broken xLights build.
Write-Host "==> Checking ispc" -ForegroundColor Cyan
$ispc = Join-Path $reloc 'bin\ispc.exe'
$want = (Read-IspcPin).version.TrimStart('v')
if (-not (Test-Path $ispc)) {
    Write-Host "    MISSING - bin\ispc.exe" -ForegroundColor Red
    $failures += 'bin\ispc.exe missing'
} else {
    $ver = (& $ispc --version 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        Write-Host "    FAILED TO RUN (exit $LASTEXITCODE): $ver" -ForegroundColor Red
        $failures += 'ispc.exe did not run'
    } elseif ($ver -notmatch "\b$([regex]::Escape($want))\b") {
        Write-Host "    WRONG VERSION - wanted $want, got: $($ver.Trim())" -ForegroundColor Red
        $failures += "ispc.exe is not $want"
    } else {
        Write-Host "    OK - ispc $want" -ForegroundColor Green
    }
}

# --- 4. Python embeds from the relocated bundle -------------------------------
# Started the way xLights starts it: isolated, home = the runtime directory,
# search path = the stdlib zip plus that directory (for the .pyd modules). The
# imports reach into the zip, a .pyd and the OpenSSL DLL it loads, and the run
# fails if any of them resolved from outside the relocated copy.
Write-Host "==> Embedding the relocated Python" -ForegroundColor Cyan
$py = Read-PythonPin
$xy = $py.minor -replace '\.', ''
$pyDir = Join-Path $reloc 'python'
$pyRuntime = Join-Path $pyDir 'runtime'
$pyNeeded = @('include\Python.h', "libs\python$xy.lib", "runtime\python$xy.dll", "runtime\python$xy.zip", 'runtime\_ssl.pyd')
$pyMissing = @($pyNeeded | Where-Object { -not (Test-Path (Join-Path $pyDir $_)) })
if ($pyMissing.Count -gt 0) {
    Write-Host "    MISSING - python\$($pyMissing -join ', python\')" -ForegroundColor Red
    $failures += "bundle missing python\$($pyMissing -join ', python\')"
} else {
    $pysmoke = Join-Path $reloc 'pysmoke.c'
    @'
#include <Python.h>
#include <stdio.h>
int wmain(int argc, wchar_t** argv) {
    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    if (PyStatus_Exception(PyConfig_SetString(&config, &config.home, argv[1]))) return 2;
    config.module_search_paths_set = 1;
    if (PyStatus_Exception(PyWideStringList_Append(&config.module_search_paths, argv[2]))) return 2;
    if (PyStatus_Exception(PyWideStringList_Append(&config.module_search_paths, argv[1]))) return 2;
    PyStatus st = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(st)) { printf("init: %s\n", st.err_msg ? st.err_msg : "?"); return 3; }
    int rc = PyRun_SimpleString(
        "import sys, os.path, ssl, json, sqlite3, decimal, ctypes, _ssl\n"
        "home = os.path.realpath(sys.prefix)\n"
        "where = [os.path.realpath(m.__file__) for m in (json, _ssl)]\n"
        "assert all(w.startswith(home + os.sep) for w in where), (home, where)\n"
        "print(sys.version.split()[0], ssl.OPENSSL_VERSION, sys.prefix)\n");
    return Py_FinalizeEx() < 0 ? 4 : (rc ? 5 : 0);
}
'@ | Set-Content -Encoding Ascii $pysmoke

    Push-Location $reloc
    try {
        $clArgs = @('/nologo', '/MD', "/I$pyDir\include", 'pysmoke.c', '/Fe:pysmoke.exe',
                    '/link', "/LIBPATH:$pyDir\libs")
        & cl @clArgs 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "    LINK FAILED (cl exit $LASTEXITCODE)" -ForegroundColor Red
            & cl @clArgs 2>&1 | Select-Object -Last 12 | ForEach-Object { Write-Host "      $_" }
            $failures += 'Python smoke test did not link'
        } else {
            # python3XY.dll goes beside xLights.exe; PATH stands in for that here.
            $env:PATH = "$pyRuntime;$env:PATH"
            # A failing import prints a traceback on stderr, which 'Stop' would
            # turn into a terminating error before the exit code is read.
            $prevEAP = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { $out = & "$reloc\pysmoke.exe" $pyRuntime (Join-Path $pyRuntime "python$xy.zip") 2>&1 | Out-String }
            finally { $ErrorActionPreference = $prevEAP }
            $out = $out.Trim()
            if ($LASTEXITCODE -eq 0) {
                Write-Host "    OK - $out" -ForegroundColor Green
            } else {
                Write-Host "    RAN BUT FAILED (exit $LASTEXITCODE): $out" -ForegroundColor Red
                $failures += 'Python smoke test did not run from the relocated copy'
            }
        }
    } finally { Pop-Location }
}

Remove-Item -Recurse -Force $reloc -ErrorAction SilentlyContinue
Write-Host ""
if ($failures.Count -gt 0) {
    throw "verify_bundle: FAILED - $($failures -join '; ')"
}
Write-Host "verify_bundle: bundle is relocatable and usable." -ForegroundColor Green

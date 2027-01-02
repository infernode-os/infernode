#
# Build script for Windows x86-64 (amd64) - SDL3 GUI Emulator
# Run this from a Visual Studio Developer Command Prompt (x64).
#
# Prerequisites:
#   - MSVC (cl.exe, ml64.exe, link.exe) in PATH
#   - SDL3 installed (vcpkg, manual install, or set SDL3DIR)
#   - Run build-windows-amd64.ps1 first (builds libraries)
#
# Usage:
#   .\build-windows-sdl3.ps1
#   .\build-windows-sdl3.ps1 -SDL3Dir "C:\path\to\sdl3"
#

param(
    [string]$SDL3Dir = "",
    [string]$Fido2Dir = ""
)

$ErrorActionPreference = "Stop"

Write-Host "=== InferNode Windows x86-64 SDL3 GUI Build ===" -ForegroundColor Cyan
Write-Host ""

$ROOT = (Get-Location).Path
$BinDir = "$ROOT\Nt\amd64\bin"
$LibDir = "$ROOT\Nt\amd64\lib"

# Verify libraries were built first
if (-not (Test-Path "$LibDir\libinterp.lib")) {
    Write-Host "ERROR: Libraries not found. Run build-windows-amd64.ps1 first." -ForegroundColor Red
    exit 1
}

# =============================================
# Find SDL3
# =============================================
$sdl3Found = $false
$sdl3Include = ""
$sdl3Lib = ""
$sdl3DllDir = ""

# Helper: resolve lib/dll paths (official SDK has lib/x64/, vcpkg has lib/)
function Resolve-SDL3Paths {
    param([string]$Dir)
    $inc = "$Dir\include"
    $lib = ""; $dll = ""
    if (Test-Path "$Dir\lib\x64\SDL3.lib") {
        $lib = "$Dir\lib\x64\SDL3.lib"
        $dll = "$Dir\lib\x64"
    } elseif (Test-Path "$Dir\lib\SDL3.lib") {
        $lib = "$Dir\lib\SDL3.lib"
        $dll = "$Dir\bin"
    }
    return @{ Include=$inc; Lib=$lib; DllDir=$dll }
}

# Check explicit parameter
if ($SDL3Dir -ne "" -and (Test-Path "$SDL3Dir\include\SDL3\SDL.h")) {
    $paths = Resolve-SDL3Paths $SDL3Dir
    $sdl3Include = $paths.Include; $sdl3Lib = $paths.Lib; $sdl3DllDir = $paths.DllDir
    $sdl3Found = $true
    Write-Host "SDL3 found at: $SDL3Dir (parameter)" -ForegroundColor Green
}

# Check environment variable
if (-not $sdl3Found -and $env:SDL3DIR -and (Test-Path "$env:SDL3DIR\include\SDL3\SDL.h")) {
    $SDL3Dir = $env:SDL3DIR
    $paths = Resolve-SDL3Paths $SDL3Dir
    $sdl3Include = $paths.Include; $sdl3Lib = $paths.Lib; $sdl3DllDir = $paths.DllDir
    $sdl3Found = $true
    Write-Host "SDL3 found at: $SDL3Dir (environment)" -ForegroundColor Green
}

# Check local SDL3-dev directory (from official GitHub release)
if (-not $sdl3Found) {
    $localPaths = @(
        "$ROOT\SDL3-dev\SDL3-3.4.0",
        "$ROOT\SDL3-dev\SDL3-*"
    )
    foreach ($lp in $localPaths) {
        $resolved = Resolve-Path $lp -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($resolved -and (Test-Path "$($resolved.Path)\include\SDL3\SDL.h")) {
            $SDL3Dir = $resolved.Path
            $paths = Resolve-SDL3Paths $SDL3Dir
            $sdl3Include = $paths.Include; $sdl3Lib = $paths.Lib; $sdl3DllDir = $paths.DllDir
            $sdl3Found = $true
            Write-Host "SDL3 found at: $SDL3Dir (local)" -ForegroundColor Green
            break
        }
    }
}

# Check vcpkg
if (-not $sdl3Found) {
    $vcpkgPaths = @(
        "C:\vcpkg\installed\x64-windows",
        "$env:VCPKG_ROOT\installed\x64-windows",
        "$env:USERPROFILE\vcpkg\installed\x64-windows"
    )
    foreach ($vp in $vcpkgPaths) {
        if (Test-Path "$vp\include\SDL3\SDL.h") {
            $SDL3Dir = $vp
            $paths = Resolve-SDL3Paths $SDL3Dir
            $sdl3Include = $paths.Include; $sdl3Lib = $paths.Lib; $sdl3DllDir = $paths.DllDir
            $sdl3Found = $true
            Write-Host "SDL3 found at: $vp (vcpkg)" -ForegroundColor Green
            break
        }
    }
}

if (-not $sdl3Found) {
    Write-Host "ERROR: SDL3 not found." -ForegroundColor Red
    Write-Host ""
    Write-Host "Install SDL3 via one of:"
    Write-Host "  Download from https://github.com/libsdl-org/SDL/releases (SDL3-devel-*-VC.zip)"
    Write-Host "  Extract to $ROOT\SDL3-dev\"
    Write-Host "  Or: vcpkg install sdl3:x64-windows"
    Write-Host "  Or: set SDL3DIR environment variable"
    Write-Host "  Or: pass -SDL3Dir parameter"
    exit 1
}

# =============================================
# Find libfido2 (optional - for /dev/2fa, YubiKey/FIDO2)
# =============================================
# Mirrors the SDL3 discovery above but is OPTIONAL: when libfido2 is not found
# the emu still builds, with the #h (2fa) device degraded to its stub bridge
# (available=0). vcpkg's fido2:x64-windows lays out lib/fido2.lib + bin/fido2.dll;
# the Yubico binary release uses the same include/lib/bin shape.
$fido2Found = $false
$fido2Include = ""
$fido2Lib = ""
$fido2DllDir = ""

function Resolve-Fido2Paths {
    param([string]$Dir)
    $inc = "$Dir\include"
    $lib = ""; $dll = ""
    if (Test-Path "$Dir\lib\fido2.lib") {
        $lib = "$Dir\lib\fido2.lib"
        if (Test-Path "$Dir\bin\fido2.dll") { $dll = "$Dir\bin" }
        elseif (Test-Path "$Dir\lib\fido2.dll") { $dll = "$Dir\lib" }
    }
    return @{ Include=$inc; Lib=$lib; DllDir=$dll }
}

# Candidate prefixes: -Fido2Dir parameter, FIDO2DIR env, then the usual vcpkg trees.
$fido2Candidates = @()
if ($Fido2Dir -ne "") { $fido2Candidates += $Fido2Dir }
if ($env:FIDO2DIR)    { $fido2Candidates += $env:FIDO2DIR }
$fido2Candidates += @(
    "C:\vcpkg\installed\x64-windows",
    "$env:VCPKG_ROOT\installed\x64-windows",
    "$env:USERPROFILE\vcpkg\installed\x64-windows"
)
foreach ($cand in $fido2Candidates) {
    if ($cand -and (Test-Path "$cand\include\fido.h") -and (Test-Path "$cand\lib\fido2.lib")) {
        $paths = Resolve-Fido2Paths $cand
        $fido2Include = $paths.Include; $fido2Lib = $paths.Lib; $fido2DllDir = $paths.DllDir
        $fido2Found = $true
        Write-Host "libfido2 found at: $cand (/dev/2fa enabled)" -ForegroundColor Green
        break
    }
}
if (-not $fido2Found) {
    Write-Host "libfido2 not found - building /dev/2fa as a stub (available=0)." -ForegroundColor Yellow
    Write-Host "  Install with: vcpkg install fido2:x64-windows  (then re-run, or pass -Fido2Dir)" -ForegroundColor Yellow
}
Write-Host ""

# Check for MSVC tools
$tools = @("cl.exe", "ml64.exe", "link.exe")
foreach ($tool in $tools) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Write-Host "ERROR: $tool not found. Run from a Visual Studio Developer Command Prompt (x64)." -ForegroundColor Red
        exit 1
    }
}
Write-Host ""

# =============================================
# Build SDL3 GUI Emulator
# =============================================
Write-Host "=== Building SDL3 GUI Emulator ===" -ForegroundColor Cyan
Push-Location "$ROOT\emu\Nt"

# Clean all .obj files for a fresh GUI build
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

# Regenerate the Srv runtime-module headers with the 64-bit limbo built by
# build-windows-amd64.ps1. The committed copies in this directory came
# from the old OBJTYPE=386 mkfile and encode 32-bit WORDs (temps[12],
# frame size 40), which corrupts F_Srv_iph2a on amd64 and triggers a
# NULL-pointer AV inside string2c. See docs/postmortems/
# 2026-05-14-windows-jit-seh-unwind.md (INFR-69) for the diagnosis.
$LIMBO = "$BinDir\limbo.exe"
if (Test-Path $LIMBO) {
    Write-Host "  Regenerating Srv runtime headers..."
    & $LIMBO -a -I "$ROOT\module" "$ROOT\module\srvrunt.b" 2>$null | Set-Content -Path "srv.h" -Encoding ASCII
    & $LIMBO -t Srv -I "$ROOT\module" "$ROOT\module\srvrunt.b" 2>$null | Set-Content -Path "srvm.h" -Encoding ASCII
}

# Extra compiler and linker flags from the environment, for a build of
# another kind (tools/sanemu.ps1: /fsanitize=address /DSANMALLOC). Unset,
# the build is as it was.
$ExtraCFlags = @()
if ($env:INFERNODE_CFLAGS) { $ExtraCFlags = @($env:INFERNODE_CFLAGS -split '\s+' | Where-Object { $_ }) }
$ExtraLDFlags = @()
if ($env:INFERNODE_LDFLAGS) { $ExtraLDFlags = @($env:INFERNODE_LDFLAGS -split '\s+' | Where-Object { $_ }) }

$emuCFlags = @(
    "/nologo", "/c", "/O2", "/Gy", "/GF", "/MT",
    "/W3", "/we4013", "/wd4018", "/wd4244", "/wd4245", "/wd4068",
    "/wd4090", "/wd4554", "/wd4146", "/wd4996", "/wd4305",
    "/wd4102", "/wd4761",
    "/DEMU", "/D_AMD64_", "/DWINDOWS_AMD64", "/DGUI_SDL3",
    "/I.", "/I..\port",
    "/I$ROOT\Nt\amd64\include",
    "/I$ROOT\include",
    "/I$ROOT\libinterp",
    "/I$sdl3Include"
)
$emuCFlags += $ExtraCFlags

# The speech engine (#W, emu/port/devspeech.c), the one every platform
# has: whisper.cpp and flite, where build-speech-windows.ps1 has put
# them.  Without them #W is there and says "stt none", "tts none".
$speechDir = if ($env:SPEECH_PREFIX) { $env:SPEECH_PREFIX } else { "$env:USERPROFILE\sdks\speech-windows-amd64" }
$speechLibs = @()
if ((Test-Path "$speechDir\bin\infernode-whisper.dll") -and (Test-Path "$speechDir\lib\flite.lib")) {
    $emuCFlags += "/DHAVE_WHISPER", "/DHAVE_FLITE", "/I$speechDir\include"
    foreach ($l in "infernode-whisper", "flite_cmu_us_slt", "flite_cmu_us_rms", "flite_cmu_us_awb",
        "flite_cmu_us_kal16", "flite_usenglish", "flite_cmulex", "flite") {
        $speechLibs += "$speechDir\lib\$l.lib"
    }
    # the emulator starts without the DLL: devspeech.c asks for it
    $speechLibs += "delayimp.lib", "/DELAYLOAD:infernode-whisper.dll"
    Copy-Item "$speechDir\bin\infernode-whisper.dll" "$ROOT\emu\Nt\infernode-whisper.dll" -Force
    Write-Host "Speech engine libraries found at: $speechDir" -ForegroundColor Green
} else {
    Write-Host "Speech engine libraries not found - #W will say stt none, tts none (build-speech-windows.ps1)" -ForegroundColor Yellow
}
if ($fido2Found) {
    $emuCFlags += "/DHAVE_FIDO2"
    $emuCFlags += "/I$fido2Include"
}

# Platform-specific source files (from emu/Nt/)
Write-Host "  Compiling platform sources..."
$ntSources = @(
    "os.c", "cmd.c", "no_win.c", "fp.c",
    "devfs.c",
    "ipif6.c",
    "audio-sdl3.c",
    "jit-unwind.c"
)
foreach ($src in $ntSources) {
    if (Test-Path $src) {
        Write-Host "    $src"
        & cl.exe @emuCFlags $src
        if ($LASTEXITCODE -ne 0) {
            Write-Host "ERROR: Failed to compile $src" -ForegroundColor Red
            exit 1
        }
    }
}

# Assemble AMD64 assembly
Write-Host "  Assembling asm-amd64-win.asm..."
& ml64.exe /nologo /c asm-amd64-win.asm
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to assemble asm-amd64-win.asm" -ForegroundColor Red
    exit 1
}

# Compile SDL3 backend from port/
Write-Host "  Compiling draw-sdl3.c..."
& cl.exe @emuCFlags "..\port\draw-sdl3.c"
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to compile draw-sdl3.c" -ForegroundColor Red
    exit 1
}

# Port source files (from emu/port/)
Write-Host "  Compiling port sources..."
$portSources = @(
    "alloc.c", "cache.c", "chan.c", "dev.c", "devtab.c", "dial.c",
    "devaux.c", "eve.c", "kstr.c", "ref.c",
    "dis.c", "discall.c", "env.c", "error.c", "errstr.c",
    "exception.c", "exportfs.c", "inferno.c", "latin1.c",
    "main.c", "parse.c", "pgrp.c", "print.c", "proc.c",
    "qio.c", "random.c", "sysfile.c", "uqid.c",
    "lock.c",
    "devcons.c", "devdraw.c", "devdup.c", "devenv.c", "devip.c",
    "devmnt.c", "devpipe.c", "devpointer.c", "devprog.c", "devroot.c",
    "devsnarf.c", "devsrv.c", "devssl.c", "devcmd.c", "devwmsz.c",
    "devtfa.c", "fido2bridge.c",
    "devaudio.c", "audiomix.c", "devspeech.c",
    "ipaux.c", "srv.c"
)
foreach ($src in $portSources) {
    $srcPath = "..\port\$src"
    if (Test-Path $srcPath) {
        Write-Host "    port/$src"
        & cl.exe @emuCFlags $srcPath
        if ($LASTEXITCODE -ne 0) {
            Write-Host "ERROR: Failed to compile port/$src" -ForegroundColor Red
            exit 1
        }
    }
}

# Generate GUI config .c file
Write-Host "  Generating emu-gui-config.c..."
$guiConfigC = @"
#include "dat.h"
#include "fns.h"
#include "error.h"
#include "interp.h"

/*
 * Root filesystem tables.
 * qid 0: / (root)
 * qid 1: dev
 * qid 2: fd
 * qid 3: prog
 * qid 4: net
 * qid 5: chan
 * qid 6: env
 * qid 7: nvfs (a mount point: tools/sysfuzz binds its scratch there, as on Linux)
 * qid 8: prof
 */
int rootmaxq = 9;

Dirtab roottab[9] = {
	"",	{0, 0, QTDIR},	0,	0555,
	"dev",	{1, 0, QTDIR},	0,	0555,
	"fd",	{2, 0, QTDIR},	0,	0555,
	"prog",	{3, 0, QTDIR},	0,	0555,
	"net",	{4, 0, QTDIR},	0,	0555,
	"chan",	{5, 0, QTDIR},	0,	0555,
	"env",	{6, 0, QTDIR},	0,	0555,
	"nvfs",	{7, 0, QTDIR},	0,	0555,
	"prof",	{8, 0, QTDIR},	0,	0555,
};

Rootdata rootdata[9] = {
	0,	&roottab[1],	8,	nil,
	0,	nil,	0,	nil,
	0,	nil,	0,	nil,
	0,	nil,	0,	nil,
	0,	nil,	0,	nil,
	0,	nil,	0,	nil,
	0,	nil,	0,	nil,
	0,	nil,	0,	nil,
	0,	nil,	0,	nil,
};

extern Dev rootdevtab;
extern Dev consdevtab;
extern Dev envdevtab;
extern Dev mntdevtab;
extern Dev pipedevtab;
extern Dev progdevtab;
extern Dev srvdevtab;
extern Dev dupdevtab;
extern Dev ssldevtab;
extern Dev fsdevtab;
extern Dev cmddevtab;
extern Dev drawdevtab;
extern Dev ipdevtab;
extern Dev pointerdevtab;
extern Dev snarfdevtab;
extern Dev wmszdevtab;
extern Dev audiodevtab;
extern Dev speechdevtab;
extern Dev tfadevtab;

Dev* devtab[]={
	&rootdevtab,
	&consdevtab,
	&envdevtab,
	&mntdevtab,
	&pipedevtab,
	&progdevtab,
	&srvdevtab,
	&dupdevtab,
	&ssldevtab,
	&fsdevtab,
	&cmddevtab,
	&drawdevtab,
	&ipdevtab,
	&pointerdevtab,
	&snarfdevtab,
	&wmszdevtab,
	&audiodevtab,
	&speechdevtab,
	&tfadevtab,
	nil,
};

void links(void){
}

extern void sysmodinit(void);
extern void drawmodinit(void);
extern void mathmodinit(void);
extern void srvmodinit(void);
extern void keyringmodinit(void);
extern void ipintsmodinit(void);
extern void tkmodinit(void);
extern void i420modinit(void);
extern void tensormodinit(void);
extern void bayermodinit(void);
void modinit(void){
	sysmodinit();
	drawmodinit();
	mathmodinit();
	srvmodinit();
	keyringmodinit();
	ipintsmodinit();
	tkmodinit();
	i420modinit();
	tensormodinit();
	bayermodinit();
}

char* conffile = "emu-gui";
ulong kerndate = 0;
"@
$guiConfigC | Set-Content -Path "emu-gui-config.c" -Encoding ASCII
& cl.exe @emuCFlags "emu-gui-config.c"
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to compile emu-gui-config.c" -ForegroundColor Red
    exit 1
}

# Link the GUI emulator
Write-Host "  Linking o.emu.exe (SDL3 GUI)..."
$allObjs = Get-ChildItem -Path "." -Filter "*.obj" | ForEach-Object { $_.Name }

# Assemble the static library list. $fido2Lib is empty when libfido2 was not
# found (stub bridge build); only pass it to the linker when it resolves, so an
# empty token never reaches link.exe as a bogus "''" input file.
$linkLibs = @(
    "$LibDir\libinterp.lib",
    "$LibDir\libtk.lib",
    "$LibDir\libkeyring.lib",
    "$LibDir\libsec.lib",
    "$LibDir\libmp.lib",
    "$LibDir\libmath.lib",
    "$LibDir\libdraw.lib",
    "$LibDir\libmemlayer.lib",
    "$LibDir\libmemdraw.lib",
    "$LibDir\lib9.lib",
    $sdl3Lib
)
if ($fido2Found -and $fido2Lib -ne "") { $linkLibs += $fido2Lib }
$linkLibs += $speechLibs

& link.exe /nologo @ExtraLDFlags /subsystem:console /ENTRY:wmainCRTStartup /MAP `
    "/OUT:o.emu.exe" `
    @allObjs `
    @linkLibs `
    ws2_32.lib user32.lib gdi32.lib advapi32.lib winmm.lib mpr.lib kernel32.lib shell32.lib bcrypt.lib
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to link o.emu.exe" -ForegroundColor Red
    exit 1
}
Write-Host "  o.emu.exe (SDL3 GUI) built" -ForegroundColor Green
Pop-Location

# Copy SDL3.dll next to the executable if available
if ($sdl3DllDir -ne "" -and (Test-Path "$sdl3DllDir\SDL3.dll")) {
    Copy-Item "$sdl3DllDir\SDL3.dll" "$ROOT\emu\Nt\SDL3.dll" -Force
    Write-Host "  Copied SDL3.dll to emu\Nt\" -ForegroundColor Green
}

# Copy fido2.dll (+ its runtime deps) next to the executable if libfido2 was
# linked. o.emu.exe imports fido2.dll directly, so a missing dependency stops
# the emulator from starting at all. The dependency names are not fixed (vcpkg's
# zlib has shipped as both zlib1.dll and libz.dll; other libfido2 builds use
# LibreSSL's crypto-NN.dll), so walk the import tables with dumpbin and copy
# every DLL that resolves in the libfido2 bin dir; anything not found there is
# a system DLL. The release packaging step bundles emu\Nt\*.dll.
if ($fido2Found -and $fido2DllDir -ne "") {
    $queue = New-Object System.Collections.Generic.Queue[string]
    $queue.Enqueue("fido2.dll")
    $seen = @{}
    while ($queue.Count -gt 0) {
        $dll = $queue.Dequeue()
        if ($seen.ContainsKey($dll.ToLower())) { continue }
        $seen[$dll.ToLower()] = $true
        $src = Join-Path $fido2DllDir $dll
        if (-not (Test-Path $src)) { continue }
        Copy-Item $src "$ROOT\emu\Nt\$dll" -Force
        Write-Host "  Copied $dll to emu\Nt\" -ForegroundColor Green
        foreach ($line in (& dumpbin /nologo /dependents $src)) {
            if ($line -match '^\s+(\S+\.dll)\s*$') { $queue.Enqueue($Matches[1]) }
        }
    }
}

# The Visual C++ runtime the DLLs beside o.emu.exe were built against
# (vcpkg's and Yubico's libfido2, libcrypto, zlib and libcbor import
# VCRUNTIME140.dll). It is not part of Windows: it comes with the VC++
# redistributable, which GitHub's runners and most developers' machines have
# and a new PC need not, so a release without it started there with
# "VCRUNTIME140.dll was not found". Microsoft lets an application carry these
# beside itself (app-local deployment); they are copied from this Visual
# Studio's redistributable folder, and the build fails if one is needed and
# not there. o.emu.exe itself is linked with the static runtime.
function Find-VcCrtDir {
    $roots = @()
    if ($env:VCToolsRedistDir) { $roots += $env:VCToolsRedistDir }
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $vs = & $vswhere -latest -products * -property installationPath
        if ($vs) {
            $roots += Get-ChildItem "$vs\VC\Redist\MSVC\*" -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending | ForEach-Object { $_.FullName }
        }
    }
    foreach ($r in $roots) {
        $d = Get-ChildItem "$r\x64\Microsoft.VC14*.CRT" -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -First 1
        if ($d -and (Test-Path "$($d.FullName)\vcruntime140.dll")) { return $d.FullName }
    }
    return $null
}
$crtWanted = @{}
foreach ($bin in @(Get-Item "$ROOT\emu\Nt\o.emu.exe") + @(Get-ChildItem "$ROOT\emu\Nt\*.dll")) {
    foreach ($line in (& dumpbin /nologo /dependents $bin.FullName)) {
        if ($line -match '^\s+((vcruntime|msvcp|concrt|vccorlib)\S*\.dll)\s*$') { $crtWanted[$Matches[1].ToLower()] = $true }
    }
}
if ($crtWanted.Count -gt 0) {
    $crtDir = Find-VcCrtDir
    if (-not $crtDir) {
        Write-Host "ERROR: the DLLs beside o.emu.exe need the Visual C++ runtime ($($crtWanted.Keys -join ', '))" -ForegroundColor Red
        Write-Host "       and no VC\Redist\MSVC\*\x64\Microsoft.VC14*.CRT was found to bundle it from." -ForegroundColor Red
        exit 1
    }
    foreach ($dll in $crtWanted.Keys) {
        if (-not (Test-Path "$crtDir\$dll")) {
            Write-Host "ERROR: $dll is needed and not in $crtDir" -ForegroundColor Red
            exit 1
        }
        Copy-Item "$crtDir\$dll" "$ROOT\emu\Nt\$dll" -Force
        Write-Host "  Copied $dll (Visual C++ runtime) to emu\Nt\" -ForegroundColor Green
    }
}

# =============================================
# Build Summary
# =============================================
Write-Host ""
Write-Host "=== Build Summary ===" -ForegroundColor Cyan
Write-Host ""

$emuPath = "$ROOT\emu\Nt\o.emu.exe"
if (Test-Path $emuPath) {
    $size = (Get-Item $emuPath).Length / 1KB
    Write-Host "SUCCESS: SDL3 GUI Emulator built at $emuPath" -ForegroundColor Green
    Write-Host "  Size: $([math]::Round($size, 1)) KB"
    Write-Host ""

    # Chain the launcher build. The 3-script Windows chain is:
    #   build-windows-amd64.ps1 -> build-windows-sdl3.ps1 -> emu\Nt\build-launcher.ps1
    # build-dev-bundle.ps1 / package-windows-zip.ps1 / release.yml all
    # assume InferNode.exe exists by the time the SDL3 emu is built.
    # Running each script manually and forgetting the launcher step is
    # the GH #230 round-2 trap; chain it here when cl.exe is available.
    $launcherScript = "$ROOT\emu\Nt\build-launcher.ps1"
    if ((Get-Command cl.exe -ErrorAction SilentlyContinue) -and (Test-Path $launcherScript)) {
        Write-Host "=== Building InferNode.exe launcher ===" -ForegroundColor Cyan
        & $launcherScript
        if ($LASTEXITCODE -ne 0) {
            Write-Host "WARNING: launcher build failed (exit $LASTEXITCODE)." -ForegroundColor Yellow
            Write-Host "         The SDL3 emu is still usable directly; re-run" -ForegroundColor Yellow
            Write-Host "         emu\Nt\build-launcher.ps1 to retry the launcher." -ForegroundColor Yellow
        }
        Write-Host ""
    } else {
        Write-Host "InferNode.exe launcher not chained:" -ForegroundColor Yellow
        if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
            Write-Host "  cl.exe not on PATH. Open the x64 Native Tools Command Prompt" -ForegroundColor Yellow
            Write-Host "  for VS 2022, then run: .\emu\Nt\build-launcher.ps1" -ForegroundColor Yellow
        } else {
            Write-Host "  $launcherScript not found." -ForegroundColor Yellow
        }
        Write-Host ""
    }

    Write-Host "Run from terminal (standard dev path):" -ForegroundColor Yellow
    Write-Host "  $ROOT\emu\Nt\o.emu.exe -c1 -pheap=1024m -pmain=1024m -pimage=1024m -r $ROOT sh -l /lib/lucifer/boot.sh"
    Write-Host ""
    Write-Host "  stdout/stderr stream to the terminal; Ctrl-C exits."
    Write-Host ""
    if (Test-Path "$ROOT\emu\Nt\InferNode.exe") {
        Write-Host "Or double-click emu\Nt\InferNode.exe (Windows-subsystem launcher)." -ForegroundColor Yellow
        Write-Host ""
    }
    Write-Host "To assemble a dev bundle (runs the three build scripts in sequence):" -ForegroundColor Yellow
    Write-Host "  .\build-dev-bundle.ps1"
    Write-Host ""
    if (-not (Test-Path "$ROOT\emu\Nt\SDL3.dll")) {
        Write-Host "Note: SDL3.dll must be in PATH or next to o.emu.exe." -ForegroundColor Yellow
    }
} else {
    Write-Host "Emulator binary not found." -ForegroundColor Red
    Write-Host "Check build output above for errors."
}

Write-Host ""

# Explicit exit, as build-windows-amd64.ps1 does: otherwise the last native
# command's $LASTEXITCODE (a launcher build reported above as only a warning,
# or cl/link warnings) leaks out as the script's own and fails CI.
if (Test-Path "$ROOT\emu\Nt\o.emu.exe") { exit 0 } else { exit 1 }

#
# Build script for Windows x86-64 (amd64) - Headless Emulator
# Run this from a Visual Studio Developer Command Prompt (x64).
#
# Prerequisites:
#   - MSVC (cl.exe, ml64.exe, link.exe, lib.exe) in PATH
#   - Run from project root directory
#
# Usage:
#   .\build-windows-amd64.ps1
#

$ErrorActionPreference = "Stop"

Write-Host "=== InferNode Windows x86-64 Build ===" -ForegroundColor Cyan
Write-Host ""

# Set up environment
$ROOT = (Get-Location).Path
$env:ROOT = $ROOT
$env:SYSHOST = "Nt"
$env:OBJTYPE = "amd64"
$env:SYSTARG = "Nt"

# Create output directories
$BinDir = "$ROOT\Nt\amd64\bin"
$LibDir = "$ROOT\Nt\amd64\lib"
$IncDir = "$ROOT\Nt\amd64\include"
New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
New-Item -ItemType Directory -Force -Path $LibDir | Out-Null
New-Item -ItemType Directory -Force -Path $IncDir | Out-Null

Write-Host "ROOT=$ROOT"
Write-Host "SYSHOST=$env:SYSHOST"
Write-Host "OBJTYPE=$env:OBJTYPE"
Write-Host ""

# Check for required tools
Write-Host "Checking build requirements..." -ForegroundColor Yellow

$tools = @("cl.exe", "ml64.exe", "link.exe", "lib.exe")
foreach ($tool in $tools) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Write-Host "ERROR: $tool not found. Run from a Visual Studio Developer Command Prompt (x64)." -ForegroundColor Red
        Write-Host "  Example: Open 'x64 Native Tools Command Prompt for VS 2022'"
        exit 1
    }
}
Write-Host "Build tools found." -ForegroundColor Green
Write-Host ""

# Common compiler flags
$CFLAGS = @(
    "/nologo", "/c", "/O2", "/Gy", "/GF", "/MT",
    "/W3", "/we4013", "/wd4018", "/wd4244", "/wd4245", "/wd4068",
    "/wd4090", "/wd4554", "/wd4146", "/wd4996", "/wd4305",
    "/wd4102", "/wd4761",
    "/D_AMD64_", "/DWINDOWS_AMD64",
    "/I$ROOT\Nt\amd64\include",
    "/I$ROOT\include",
    "/I$ROOT\utils\include"
)

# Extra compiler and linker flags from the environment, for a build of
# another kind (tools/sanemu.ps1: /fsanitize=address /DSANMALLOC). Unset,
# the build is as it was.
$ExtraCFlags = @()
if ($env:INFERNODE_CFLAGS) { $ExtraCFlags = @($env:INFERNODE_CFLAGS -split '\s+' | Where-Object { $_ }) }
$ExtraLDFlags = @()
if ($env:INFERNODE_LDFLAGS) { $ExtraLDFlags = @($env:INFERNODE_LDFLAGS -split '\s+' | Where-Object { $_ }) }

# Helper function to compile C files
function Compile-CFiles {
    param(
        [string]$Dir,
        [string[]]$Sources,
        [string[]]$ExtraFlags = @()
    )
    $flags = $CFLAGS + $ExtraFlags + $ExtraCFlags
    foreach ($src in $Sources) {
        $srcPath = Join-Path $Dir $src
        if (Test-Path $srcPath) {
            Write-Host "  Compiling $src..."
            & cl.exe @flags $srcPath
            if ($LASTEXITCODE -ne 0) {
                Write-Host "ERROR: Failed to compile $src" -ForegroundColor Red
                exit 1
            }
        } else {
            Write-Host "  WARNING: $src not found, skipping" -ForegroundColor Yellow
        }
    }
}

# Helper function to create static library
function Create-Library {
    param(
        [string]$Name,
        [string]$OutputDir
    )
    $objs = Get-ChildItem -Path "." -Filter "*.obj" | ForEach-Object { $_.Name }
    if ($objs.Count -eq 0) {
        Write-Host "  WARNING: No object files for $Name" -ForegroundColor Yellow
        return
    }
    & lib.exe /nologo "/OUT:$OutputDir\$Name" @objs
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Failed to create $Name" -ForegroundColor Red
        exit 1
    }
    Write-Host "  $Name built" -ForegroundColor Green
}

# =============================================
# Build libregexp
# =============================================
Write-Host "=== Building libregexp ===" -ForegroundColor Cyan
Push-Location "$ROOT\utils\libregexp"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$regexpSrc = @(
    "regcomp.c", "regerror.c", "regexec.c", "regsub.c",
    "regaux.c", "rregexec.c", "rregsub.c"
)
Compile-CFiles -Dir "." -Sources $regexpSrc
Create-Library -Name "libregexp.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build lib9
# =============================================
Write-Host "=== Building lib9 ===" -ForegroundColor Cyan
Push-Location "$ROOT\lib9"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$commonSrc = @(
    "convD2M.c", "convM2D.c", "convM2S.c", "convS2M.c",
    "fcallfmt.c", "qsort.c", "runestrlen.c", "strtoll.c", "rune.c"
)

$importSrc = @(
    "argv0.c", "charstod.c", "cistrcmp.c", "cistrncmp.c", "cistrstr.c",
    "cleanname.c", "create.c",
    "dofmt.c", "dorfmt.c", "errfmt.c", "exits.c", "fmt.c", "fmtfd.c",
    "fmtlock.c", "fmtprint.c", "fmtquote.c", "fmtrune.c", "fmtstr.c",
    "fmtvprint.c", "fprint.c", "getfields.c",
    "nulldir.c", "pow10.c", "print.c", "readn.c", "rerrstr.c",
    "runeseprint.c", "runesmprint.c", "runesnprint.c", "runevseprint.c",
    "seprint.c", "smprint.c", "snprint.c", "sprint.c",
    "strdup.c", "strecpy.c", "sysfatal.c", "tokenize.c",
    "u16.c", "u32.c", "u64.c",
    "utflen.c", "utfnlen.c", "utfrrune.c", "utfrune.c", "utfecpy.c",
    "vfprint.c", "vseprint.c", "vsmprint.c", "vsnprint.c"
)

$ntSrc = @(
    "dirstat-Nt.c", "errstr-Nt.c", "getuser-Nt.c",
    "getwd-Nt.c", "setbinmode-Nt.c", "lock-Nt-amd64.c"
)

# Extra sources
$extraSrc = @("seek.c", "isnan-posix.c")

$allSrc = $commonSrc + $importSrc + $ntSrc + $extraSrc
Compile-CFiles -Dir "." -Sources $allSrc
Create-Library -Name "lib9.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libbio
# =============================================
Write-Host "=== Building libbio ===" -ForegroundColor Cyan
Push-Location "$ROOT\libbio"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$bioSrc = @(
    "bbuffered.c", "bfildes.c", "bflush.c", "bgetrune.c", "bgetc.c",
    "bgetd.c", "binit.c", "boffset.c", "bprint.c", "bputrune.c",
    "bputc.c", "brdline.c", "brdstr.c", "bread.c", "bseek.c",
    "bvprint.c", "bwrite.c"
)
Compile-CFiles -Dir "." -Sources $bioSrc
Create-Library -Name "libbio.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build mk (Plan 9 build tool for Windows)
# =============================================
Write-Host "=== Building mk ===" -ForegroundColor Cyan
Push-Location "$ROOT\utils\mk"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$mkCommon = @(
    "arc.c", "archive.c", "bufblock.c", "env.c", "file.c",
    "graph.c", "job.c", "lex.c", "main.c", "match.c",
    "mk.c", "parse.c", "recipe.c", "rule.c", "run.c",
    "shprint.c", "symtab.c", "var.c", "varsub.c", "word.c"
)
# Use Nt.c (Windows model) and sh.c (shell type)
$mkPlatform = @("Nt.c", "sh.c")

# Write ROOT to a header file to avoid command-line quoting issues
$rootFwd = $ROOT -replace '\\','/'
$rootH = '#define ROOT "' + $rootFwd + '"'
$rootH | Set-Content -Path "$ROOT\utils\mk\rootpath.h" -Encoding ASCII
$mkFlags = @("/FI$ROOT\utils\mk\rootpath.h")
Compile-CFiles -Dir "." -Sources ($mkCommon + $mkPlatform) -ExtraFlags $mkFlags

# Link mk
$mkObjs = Get-ChildItem -Path "." -Filter "*.obj" | ForEach-Object { $_.Name }
& link.exe /nologo @ExtraLDFlags "/OUT:$BinDir\mk.exe" @mkObjs `
    "$LibDir\libregexp.lib" "$LibDir\libbio.lib" "$LibDir\lib9.lib" `
    advapi32.lib
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to link mk.exe" -ForegroundColor Red
    exit 1
}
Write-Host "  mk.exe built" -ForegroundColor Green
Pop-Location

Write-Host ""
Write-Host "=== Bootstrap Complete ===" -ForegroundColor Green
Write-Host "mk is available at: $BinDir\mk.exe"
Write-Host ""

# =============================================
# Build remaining libraries with mk
# =============================================
Write-Host "=== Building Libraries with mk ===" -ForegroundColor Cyan

# For mk-based builds, we need the mkconfig and mkfiles to work on Windows.
# Since the mk tool uses SHELLTYPE=sh, we need a Windows-compatible setup.
# For now, build the remaining libraries directly with MSVC.

# =============================================
# Build libmp (explicit source list from mkfile)
# =============================================
Write-Host "Building libmp..." -ForegroundColor Yellow
Push-Location "$ROOT\libmp"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$mpSrc = @(
    "mpaux.c", "mpfmt.c", "strtomp.c", "mptobe.c",
    "betomp.c", "letomp.c", "mpadd.c", "mpsub.c", "mpcmp.c",
    "mpmul.c", "mpleft.c", "mpright.c",
    "mpvecadd.c", "mpvecsub.c", "mpvecdigmuladd.c", "mpveccmp.c",
    "mpdigdiv.c", "mpdiv.c", "mpexp.c", "mpmod.c",
    "mpextendedgcd.c", "mpinvert.c", "mprand.c",
    "mptoi.c", "mptoui.c", "mptov.c", "mptouv.c"
)
$mpFlags = @("/I$ROOT\libmp", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include")
Compile-CFiles -Dir "." -Sources $mpSrc -ExtraFlags $mpFlags
Create-Library -Name "libmp.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libsec (explicit source list from mkfile)
# =============================================
Write-Host "Building libsec..." -ForegroundColor Yellow
Push-Location "$ROOT\libsec"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$secSrc = @(
    "aes.c", "aesarm64.c", "aesamd64.c", "aesgcm.c", "ghasharm64.c", "ghashamd64.c",
    "chacha.c", "poly1305.c", "ccpoly.c",
    "x25519.c", "ecc.c",
    "hmac.c", "hmacdrbg.c", "md5.c", "md5block.c", "sha1.c", "sha1block.c",
    "sha2.c", "sha256block.c", "sha256arm64.c", "sha512block.c",
    "rc4.c",
    "genrandom.c", "prng.c", "fastrand.c", "securezero.c", "nonce.c", "mpnonce.c",
    "secp256k1.c",
    "probably_prime.c", "smallprimetest.c", "genprime.c", "dsaprimes.c",
    "gensafeprime.c", "genstrongprime.c", "dhparams.c",
    "rsagen.c", "rsafill.c", "rsaencrypt.c", "rsadecrypt.c", "rsaalloc.c", "rsaprivtopub.c",
    "eggen.c", "egalloc.c", "egprivtopub.c",
    "egsign.c", "egverify.c",
    "dsagen.c", "dsaalloc.c", "dsaprivtopub.c", "dsasign.c", "dsaverify.c",
    "sha3.c",
    "mlkem.c", "mlkem_ntt.c", "mlkem_poly.c",
    "mldsa.c", "mldsa_ntt.c", "mldsa_poly.c",
    "slhdsa.c", "slhdsa_fors.c", "slhdsa_hash.c", "slhdsa_tree.c", "slhdsa_wots.c"
)
$secFlags = @("/I$ROOT\libsec", "/I$ROOT\libmp", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include")
Compile-CFiles -Dir "." -Sources $secSrc -ExtraFlags $secFlags
Create-Library -Name "libsec.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libmath (root + fdlibm/, FPcontrol-Nt)
# =============================================
Write-Host "Building libmath..." -ForegroundColor Yellow
Push-Location "$ROOT\libmath"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$mathRootSrc = @(
    "blas.c", "dtoa.c", "fdim.c", "FPcontrol-Nt.c",
    "gemm.c", "g_fmt.c", "gfltconv.c", "pow10.c"
)
$mathFdlibmSrc = @(
    "e_acos.c", "e_acosh.c", "e_asin.c", "e_atan2.c", "e_atanh.c",
    "e_cosh.c", "e_exp.c", "e_fmod.c", "e_hypot.c",
    "e_j0.c", "e_j1.c", "e_jn.c", "e_lgamma_r.c",
    "e_log.c", "e_log10.c", "e_pow.c", "e_rem_pio2.c",
    "e_remainder.c", "e_sinh.c", "e_sqrt.c",
    "k_cos.c", "k_rem_pio2.c", "k_sin.c", "k_tan.c",
    "s_asinh.c", "s_atan.c", "s_cbrt.c", "s_ceil.c", "s_copysign.c",
    "s_cos.c", "s_erf.c", "s_expm1.c", "s_fabs.c", "s_finite.c",
    "s_floor.c", "s_ilogb.c", "s_log1p.c",
    "s_nextafter.c", "s_rint.c", "s_scalbn.c",
    "s_sin.c", "s_tan.c", "s_tanh.c"
)
$mathFlags = @("/I$ROOT\libmath", "/I$ROOT\libmath\fdlibm", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include", "/wd4273")
Compile-CFiles -Dir "." -Sources $mathRootSrc -ExtraFlags $mathFlags
# fdlibm provides its own math implementations - disable MSVC intrinsics and suppress dll linkage warnings
$fdlibmFlags = $mathFlags + @("/Oi-", "/wd4273")
Compile-CFiles -Dir "fdlibm" -Sources $mathFdlibmSrc -ExtraFlags $fdlibmFlags
Create-Library -Name "libmath.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libmemdraw (explicit source list from mkfile)
# =============================================
Write-Host "Building libmemdraw..." -ForegroundColor Yellow
Push-Location "$ROOT\libmemdraw"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$mdSrc = @(
    "aa.c", "aapath.c",
    "arc.c", "cmap.c", "cread.c", "defont.c", "ellipse.c", "fillpoly.c",
    "hwdraw.c", "icossin.c", "icossin2.c", "iprint.c", "line.c",
    "openmemsubfont.c", "poly.c", "read.c", "string.c", "subfont.c", "warp.c", "write.c",
    "alloc.c", "cload.c", "draw.c", "load.c", "unload.c"
)
$mdFlags = @("/I$ROOT\libmemdraw", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include")
Compile-CFiles -Dir "." -Sources $mdSrc -ExtraFlags $mdFlags
Create-Library -Name "libmemdraw.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libmemlayer (explicit source list from mkfile)
# =============================================
Write-Host "Building libmemlayer..." -ForegroundColor Yellow
Push-Location "$ROOT\libmemlayer"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$mlSrc = @(
    "draw.c", "layerop.c", "ldelete.c", "lhide.c", "line.c", "load.c",
    "lorigin.c", "lsetrefresh.c", "ltofront.c", "ltorear.c", "unload.c",
    "warp.c", "lalloc.c"
)
$mlFlags = @("/I$ROOT\libmemlayer", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include")
Compile-CFiles -Dir "." -Sources $mlSrc -ExtraFlags $mlFlags
Create-Library -Name "libmemlayer.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libdraw (explicit source list from mkfile)
# =============================================
Write-Host "Building libdraw..." -ForegroundColor Yellow
Push-Location "$ROOT\libdraw"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$drawSrc = @(
    "alloc.c", "allocimagemix.c", "arith.c", "badrect.c", "bezier.c", "border.c",
    "buildfont.c", "bytesperline.c", "chan.c", "cloadimage.c", "computil.c",
    "creadimage.c", "defont.c", "draw.c", "drawrepl.c", "ellipse.c",
    "font.c", "freesubfont.c", "getdefont.c", "getsubfont.c", "init.c",
    "line.c", "mkfont.c", "openfont.c", "path.c", "poly.c", "loadimage.c",
    "readimage.c", "readsubfont.c", "rectclip.c", "replclipr.c", "rgb.c",
    "string.c", "stringbg.c", "stringsubfont.c", "stringwidth.c",
    "subfont.c", "subfontcache.c", "subfontname.c", "unloadimage.c",
    "window.c", "writecolmap.c", "writeimage.c", "writesubfont.c"
)
$drawFlags = @("/I$ROOT\libdraw", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include")
Compile-CFiles -Dir "." -Sources $drawSrc -ExtraFlags $drawFlags
Create-Library -Name "libdraw.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libtk (source list from libtk/mkfile + mkfile-std)
# =============================================
# The GUI emu's $Tk (libinterp/tk.c) is this library; without it every Tk
# program (wm/sam, wm/edit, anything through tkclient) fails to load Tk.
Write-Host "Building libtk..." -ForegroundColor Yellow
Push-Location "$ROOT\libtk"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue
$tkSrc = @(
    "ebind.c", "grids.c", "image.c", "packr.c", "panel.c", "parse.c",
    "utils.c", "varbl.c", "windw.c", "xdata.c",
    "canvs.c", "canvu.c", "carcs.c", "cbits.c", "cimag.c", "cline.c",
    "coval.c", "cpoly.c", "crect.c", "ctext.c", "cwind.c",
    "colrs.c", "entry.c", "extns.c", "frame.c", "buton.c", "label.c",
    "listb.c", "menus.c", "scale.c", "scrol.c",
    "textu.c", "textw.c", "tindx.c", "tmark.c", "ttags.c", "twind.c"
)
$tkFlags = @("/I$ROOT\libtk", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include", "/I$ROOT\libinterp")
Compile-CFiles -Dir "." -Sources $tkSrc -ExtraFlags $tkFlags
Create-Library -Name "libtk.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build limbo compiler (explicit source list from mkfile)
# =============================================
Write-Host ""
Write-Host "=== Building Limbo Compiler ===" -ForegroundColor Cyan
Push-Location "$ROOT\limbo"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

# Generate y.tab.c and y.tab.h from limbo.y if needed.
#
# Bison discovery is harder than it looks (INFR-305 round 2). The naive
# "use whatever Get-Command finds" approach broke on real users because
# win_bison.exe resolves its m4 data files (m4sugar.m4, bison.m4, etc.)
# relative to the executable path. Package managers like WinGet ship a
# thin SHIM in %LOCALAPPDATA%\Microsoft\WinGet\Links\ that proxies the
# real binary. The shim has no `data\` directory alongside, so bison
# invoked through it dies with:
#   win_bison.exe: ...\Links\data/m4sugar/m4sugar.m4: cannot open
# Same trap with choco's shimgen-based shims. Result: an install that
# `where.exe` is happy with, but a build that fails opaquely.
#
# Robust discovery here means: enumerate INSTALL directories (not shim
# dirs), then probe each candidate by actually running it against a
# minimal grammar and checking outputs. The first candidate that
# successfully generates both .c and .h wins. Only fall back to PATH
# lookup as a last resort. See INFR-305 GH #230 comment thread for the
# field reports this replaces.

# Probe a single bison binary. Returns $true iff it can compile a
# minimal grammar AND emit both .tab.c and .tab.h. This catches the
# shim-without-data-dir failure mode and any other binary that exists
# but can't actually generate parsers.
function Test-BisonWorks {
    param([string]$BisonPath)
    if (-not (Test-Path $BisonPath)) { return $false }
    $probeDir = Join-Path $env:TEMP ("infernode-bison-probe-" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $probeDir -Force | Out-Null
    try {
        $grammar = "%token NUM`n%%`nexpr: NUM ;`n"
        $gpath = Join-Path $probeDir "probe.y"
        Set-Content -Path $gpath -Value $grammar -Encoding ASCII
        Push-Location $probeDir
        try {
            $out = & $BisonPath -d -o probe.tab.c probe.y 2>&1
            $ok = ($LASTEXITCODE -eq 0) -and (Test-Path "probe.tab.c") -and (Test-Path "probe.tab.h")
            if (-not $ok) {
                # Stash the reason for the caller to log if they want.
                $script:LastBisonProbeError = "$BisonPath -> exit $LASTEXITCODE; out: $out"
            }
            return $ok
        } finally {
            Pop-Location
        }
    } finally {
        Remove-Item -Recurse -Force $probeDir -ErrorAction SilentlyContinue
    }
}

# Enumerate every plausible install location of bison on Windows and
# return the first candidate that Test-BisonWorks accepts. Search order
# is INSTALL DIRS FIRST (where the binary lives next to its data\), and
# PATH lookup only at the end (shim paths land here and usually fail).
function Find-WinBison {
    $candidates = New-Object System.Collections.Generic.List[string]
    $rejected   = New-Object System.Collections.Generic.List[string]

    # 1. Recursive scan of known install roots. Both win_bison.exe (the
    #    WinFlexBison naming) and bison.exe (msys2, cygwin, GnuWin32).
    $installRoots = @(
        "$env:LOCALAPPDATA\Microsoft\WinGet\Packages",
        "$env:ProgramData\chocolatey\lib",
        "$env:USERPROFILE\scoop\apps",
        "C:\Program Files",
        "C:\Program Files (x86)",
        "C:\msys64\usr\bin",
        "C:\cygwin64\bin",
        "C:\cygwin\bin",
        "C:\GnuWin32\bin"
    )
    foreach ($root in $installRoots) {
        if (-not (Test-Path $root)) { continue }
        foreach ($name in @("win_bison.exe", "bison.exe")) {
            Get-ChildItem -Recurse -Path $root -Filter $name -ErrorAction SilentlyContinue |
                ForEach-Object { [void]$candidates.Add($_.FullName) }
        }
    }

    # 2. PATH lookup last - Get-Command may return a shim that won't
    #    work, but it may also be the only thing a user-built install
    #    surfaces. APPEND the registry PATH to the current $env:Path
    #    (don't replace) so we pick up winget's just-installed entries
    #    AND keep any session-local additions (vcvars64's cl.exe, etc.)
    #    intact. Replacing $env:Path here breaks the rest of the build
    #    when called from a Developer Command Prompt.
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath    = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path    = "$env:Path;$machinePath;$userPath"
    foreach ($name in @("win_bison.exe", "bison.exe")) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) { [void]$candidates.Add($cmd.Source) }
    }

    # 3. Test each candidate. First that works, wins.
    $seen = @{}
    foreach ($c in $candidates) {
        if ($seen.ContainsKey($c)) { continue }
        $seen[$c] = $true
        if (Test-BisonWorks $c) { return $c }
        [void]$rejected.Add($script:LastBisonProbeError)
    }

    # 4. Stash rejection log so the caller's error message can include
    #    it - useful when a user's only install is broken.
    $script:BisonRejectionLog = $rejected
    return $null
}

if (-not (Test-Path "y.tab.c") -or -not (Test-Path "y.tab.h")) {
    Write-Host "  Searching for a working bison..."
    $bisonPath = Find-WinBison
    if (-not $bisonPath) {
        Write-Host "ERROR: no working bison found." -ForegroundColor Red
        if ($script:BisonRejectionLog -and $script:BisonRejectionLog.Count -gt 0) {
            Write-Host ""
            Write-Host "Probed candidates that did NOT work:" -ForegroundColor Red
            foreach ($r in $script:BisonRejectionLog) { Write-Host "  $r" -ForegroundColor DarkRed }
        }
        Write-Host ""
        Write-Host "Install win_flex_bison via ONE of:" -ForegroundColor Red
        Write-Host "  winget install WinFlexBison.win_flex_bison" -ForegroundColor Red
        Write-Host "  choco install winflexbison3 -y" -ForegroundColor Red
        Write-Host "  scoop install winflexbison" -ForegroundColor Red
        Write-Host ""
        Write-Host "If you installed already and still see this, your install may have" -ForegroundColor Red
        Write-Host "been damaged or the m4 data dir is missing. Reinstall and retry." -ForegroundColor Red
        exit 1
    }
    Write-Host "  Found working bison: $bisonPath"
    Write-Host "  Generating y.tab.c/h from limbo.y..."
    $bisonOut = & $bisonPath -d -o y.tab.c limbo.y 2>&1
    $bisonExit = $LASTEXITCODE
    if ($bisonExit -ne 0) {
        Write-Host "ERROR: bison failed with exit code $bisonExit" -ForegroundColor Red
        Write-Host "Bison stderr:" -ForegroundColor Red
        $bisonOut | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkRed }
        exit 1
    }
    if (-not (Test-Path "y.tab.c") -or -not (Test-Path "y.tab.h")) {
        Write-Host "ERROR: bison reported success but y.tab.c/h were not produced." -ForegroundColor Red
        Write-Host "Bison output was:" -ForegroundColor Red
        $bisonOut | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkRed }
        exit 1
    }
}

$limboSrc = @(
    "asm.c", "com.c", "decls.c", "dis.c", "dtocanon.c", "ecom.c",
    "gen.c", "lex.c", "nodes.c", "optab.c", "optim.c", "sbl.c",
    "stubs.c", "typecheck.c", "types.c", "y.tab.c"
)
# Write INCPATH to header file to avoid quoting issues
$incPathFwd = ($ROOT -replace '\\','/') + "/module"
$incPathH = '#define INCPATH "' + $incPathFwd + '"'
$incPathH | Set-Content -Path "$ROOT\limbo\incpath.h" -Encoding ASCII
$limboFlags = @("/I$ROOT\limbo", "/I$ROOT\include", "/I$ROOT\Nt\amd64\include", "/FI$ROOT\limbo\incpath.h")
Compile-CFiles -Dir "." -Sources $limboSrc -ExtraFlags $limboFlags

$limboObjs = Get-ChildItem -Path "." -Filter "*.obj" | ForEach-Object { $_.Name }
# 8 MB stack, as limbo gets by default on Linux and macOS: the 1 MB Windows
# default overflows (0xC00000FD) on large tables such as appl/lib/ida/idatab.b,
# leaving a 0-byte .dis behind.
& link.exe /nologo @ExtraLDFlags /STACK:8388608 "/OUT:$BinDir\limbo.exe" @limboObjs `
    "$LibDir\libbio.lib" "$LibDir\libmath.lib" "$LibDir\libsec.lib" `
    "$LibDir\libmp.lib" "$LibDir\lib9.lib" `
    advapi32.lib
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to link limbo.exe" -ForegroundColor Red
    exit 1
}
Write-Host "  limbo.exe built" -ForegroundColor Green
Pop-Location

# Verify limbo was built
if (-not (Test-Path "$BinDir\limbo.exe")) {
    Write-Host "ERROR: limbo compiler not built!" -ForegroundColor Red
    exit 1
}

# =============================================
# Build libinterp (interpreter + AMD64 JIT compiler)
# =============================================
Write-Host ""
Write-Host "=== Building libinterp ===" -ForegroundColor Cyan
Push-Location "$ROOT\libinterp"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

# Generate required headers using the limbo compiler
$LIMBO = "$BinDir\limbo.exe"
Write-Host "  Generating runtime headers..."
& $LIMBO -a -I "$ROOT\module" "$ROOT\module\runt.m" 2>$null | Set-Content -Path "runt.h" -Encoding ASCII
& $LIMBO -t Sys -I "$ROOT\module" "$ROOT\module\runt.m" 2>$null | Set-Content -Path "sysmod.h" -Encoding ASCII
& $LIMBO -t Draw -I "$ROOT\module" "$ROOT\module\runt.m" 2>$null | Set-Content -Path "drawmod.h" -Encoding ASCII
& $LIMBO -t Math -I "$ROOT\module" "$ROOT\module\runt.m" 2>$null | Set-Content -Path "mathmod.h" -Encoding ASCII
& $LIMBO -t Keyring -I "$ROOT\module" "keyringif.m" 2>$null | Set-Content -Path "keyring.h" -Encoding ASCII
& $LIMBO -a -I "$ROOT\module" "keyringif.m" 2>$null | Set-Content -Path "keyringif.h" -Encoding ASCII
& $LIMBO -t Loader -I "$ROOT\module" "$ROOT\module\runt.m" 2>$null | Set-Content -Path "loadermod.h" -Encoding ASCII
& $LIMBO -t IPints -I "$ROOT\module" "$ROOT\module\ipints.m" 2>$null | Set-Content -Path "ipintsmod.h" -Encoding ASCII
& $LIMBO -t Tk -I "$ROOT\module" "$ROOT\module\runt.m" 2>$null | Set-Content -Path "tkmod.h" -Encoding ASCII
& $LIMBO -t I420 -I "$ROOT\module" "i420if.m" 2>$null | Set-Content -Path "i420mod.h" -Encoding ASCII
& $LIMBO -a -I "$ROOT\module" "i420if.m" 2>$null | Set-Content -Path "i420if.h" -Encoding ASCII
& $LIMBO -t Tensor -I "$ROOT\module" "tensorif.m" 2>$null | Set-Content -Path "tensormod.h" -Encoding ASCII
& $LIMBO -a -I "$ROOT\module" "tensorif.m" 2>$null | Set-Content -Path "tensorif.h" -Encoding ASCII
& $LIMBO -t Bayer -I "$ROOT\module" "bayerif.m" 2>$null | Set-Content -Path "bayermod.h" -Encoding ASCII
& $LIMBO -a -I "$ROOT\module" "bayerif.m" 2>$null | Set-Content -Path "bayerif.h" -Encoding ASCII

$interpSrc = @(
    "alt.c", "conv.c", "dec.c", "draw.c", "gc.c", "geom.c",
    "heap.c", "heapaudit.c", "ipint.c", "link.c", "load.c", "math.c",
    "raise.c", "readmod.c", "relink.c", "runt.c", "sign.c", "stack.c", "tk.c",
    "validstk.c", "xec.c", "das-amd64.c", "comp-amd64.c", "keyring.c", "string.c",
    "i420.c", "tensor.c", "bayer.c"
)
$interpFlags = @(
    "/DEMU", "/I.", "/I$ROOT\include",
    "/I$ROOT\Nt\amd64\include", "/I$ROOT\libinterp"
)
Compile-CFiles -Dir "." -Sources $interpSrc -ExtraFlags $interpFlags
Create-Library -Name "libinterp.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build libkeyring
# =============================================
Write-Host "Building libkeyring..." -ForegroundColor Yellow
Push-Location "$ROOT\libkeyring"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

$krSrc = Get-ChildItem -Path "." -Filter "*.c" | ForEach-Object { $_.Name }
$krFlags = @(
    "/DEMU", "/I.", "/I$ROOT\include",
    "/I$ROOT\Nt\amd64\include", "/I$ROOT\libinterp",
    "/I$ROOT\libsec", "/I$ROOT\libmp"
)
Compile-CFiles -Dir "." -Sources $krSrc -ExtraFlags $krFlags
Create-Library -Name "libkeyring.lib" -OutputDir $LibDir
Pop-Location

# =============================================
# Build Headless Emulator
# =============================================
Write-Host ""
Write-Host "=== Building Headless Emulator ===" -ForegroundColor Cyan
Push-Location "$ROOT\emu\Nt"
Remove-Item -Force *.obj -ErrorAction SilentlyContinue

# Regenerate the Srv runtime-module headers with the freshly-built 64-bit
# limbo. The committed copies came from the old OBJTYPE=386 mkfile and
# encode 32-bit WORD sizes (temps[12], frame size 40), which corrupts the
# F_Srv_iph2a frame layout on amd64 and triggers a NULL-pointer AV inside
# string2c. See docs/postmortems/2026-05-14-windows-jit-seh-unwind.md
# (INFR-69 section) for the diagnosis.
Write-Host "  Regenerating Srv runtime headers..."
& $LIMBO -a -I "$ROOT\module" "$ROOT\module\srvrunt.b" 2>$null | Set-Content -Path "srv.h" -Encoding ASCII
& $LIMBO -t Srv -I "$ROOT\module" "$ROOT\module\srvrunt.b" 2>$null | Set-Content -Path "srvm.h" -Encoding ASCII

$emuCFlags = @(
    "/nologo", "/c", "/O2", "/Gy", "/GF", "/MT",
    "/W3", "/we4013", "/wd4018", "/wd4244", "/wd4245", "/wd4068",
    "/wd4090", "/wd4554", "/wd4146", "/wd4996", "/wd4305",
    "/wd4102", "/wd4761",
    "/DEMU", "/D_AMD64_", "/DWINDOWS_AMD64",
    "/I.", "/I..\port",
    "/I$ROOT\Nt\amd64\include",
    "/I$ROOT\include",
    "/I$ROOT\libinterp"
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

# Platform-specific source files (from emu/Nt/)
Write-Host "  Compiling platform sources..."
$ntSources = @(
    "os.c", "cmd.c", "no_win.c", "fp.c",
    "stubs-headless.c",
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
            Write-Host "WARNING: Failed to compile $src" -ForegroundColor Yellow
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
    "devcons.c", "devdup.c", "devenv.c", "devip.c",
    "devmnt.c", "devpipe.c", "devprog.c", "devroot.c",
    "devsrv.c", "devssl.c", "devcmd.c",
    "devdraw.c", "devpointer.c", "devsnarf.c", "devwmsz.c",
    "devaudio.c", "audiomix.c", "devspeech.c",
    "ipaux.c", "srv.c"
)
foreach ($src in $portSources) {
    $srcPath = "..\port\$src"
    if (Test-Path $srcPath) {
        Write-Host "    port/$src"
        & cl.exe @emuCFlags $srcPath
        if ($LASTEXITCODE -ne 0) {
            Write-Host "WARNING: Failed to compile port/$src" -ForegroundColor Yellow
        }
    }
}

# Generate config .c file for headless build
# This is equivalent to what mkdevlist generates
Write-Host "  Generating emu-headless config..."
$configC = @"
#include "dat.h"
#include "fns.h"
#include "error.h"
#include "interp.h"

/*
 * Root filesystem tables.
 * Generated from emu-headless config root section:
 *   /dev /fd /prog /net /chan /env /nvfs /prof
 * All are empty directories under /.
 *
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
	0,	&roottab[1],	8,	nil,	/* / -> children are qids 1-8 */
	0,	nil,	0,	nil,	/* dev */
	0,	nil,	0,	nil,	/* fd */
	0,	nil,	0,	nil,	/* prog */
	0,	nil,	0,	nil,	/* net */
	0,	nil,	0,	nil,	/* chan */
	0,	nil,	0,	nil,	/* env */
	0,	nil,	0,	nil,	/* nvfs */
	0,	nil,	0,	nil,	/* prof */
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
extern Dev ipdevtab;
extern Dev drawdevtab;
extern Dev pointerdevtab;
extern Dev snarfdevtab;
extern Dev wmszdevtab;
extern Dev audiodevtab;
extern Dev speechdevtab;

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
	&ipdevtab,
	&drawdevtab,
	&pointerdevtab,
	&snarfdevtab,
	&wmszdevtab,
	&audiodevtab,
	&speechdevtab,
	nil,
};

void links(void){
}

extern void sysmodinit(void);
extern void mathmodinit(void);
extern void srvmodinit(void);
extern void keyringmodinit(void);
extern void ipintsmodinit(void);
extern void drawmodinit(void);
extern void tkmodinit(void);
extern void i420modinit(void);
extern void tensormodinit(void);
extern void bayermodinit(void);
/* The same modules as the GUI emu and Linux's headless one: headless
 * Charon (wm/charon -h) and other Draw/Tk programs run without a display. */
void modinit(void){
	sysmodinit();
	drawmodinit();
	tkmodinit();
	mathmodinit();
	srvmodinit();
	keyringmodinit();
	ipintsmodinit();
	i420modinit();
	tensormodinit();
	bayermodinit();
}

char* conffile = "emu-headless";
ulong kerndate = 0;
"@
$configC | Set-Content -Path "emu-config.c" -Encoding ASCII
& cl.exe @emuCFlags "emu-config.c"

# Link the emulator
Write-Host "  Linking o.emu.exe..."
$allObjs = Get-ChildItem -Path "." -Filter "*.obj" | ForEach-Object { $_.Name }

& link.exe /nologo @ExtraLDFlags /subsystem:console /ENTRY:wmainCRTStartup `
    "/OUT:o.emu.exe" `
    @allObjs `
    "$LibDir\libinterp.lib" `
    "$LibDir\libtk.lib" `
    "$LibDir\libkeyring.lib" `
    "$LibDir\libsec.lib" `
    "$LibDir\libmp.lib" `
    "$LibDir\libmath.lib" `
    "$LibDir\libdraw.lib" `
    "$LibDir\libmemlayer.lib" `
    "$LibDir\libmemdraw.lib" `
    "$LibDir\lib9.lib" `
    @speechLibs `
    ws2_32.lib user32.lib gdi32.lib advapi32.lib winmm.lib mpr.lib kernel32.lib bcrypt.lib
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to link o.emu.exe" -ForegroundColor Red
    exit 1
}
Write-Host "  o.emu.exe built" -ForegroundColor Green
Pop-Location

# =============================================
# Build Dis bytecode
# =============================================
Write-Host ""
Write-Host "=== Building Dis Bytecode ===" -ForegroundColor Cyan

# The whole tree with mk, as on Linux and macOS (tools/verify-dis-build.sh:
# appl, appl/mpeg, appl/veltro and tests, then a check against
# tools/dis-manifest.txt).  mk is what installs each module where its PATH
# constant says -- sh.dis to dis/sh.dis, not dis/sh/ -- so no per-directory
# list here can drift from the mkfiles.  mk runs its recipes with a POSIX sh,
# so this needs Git for Windows' bash (not WSL's System32\bash.exe).
$bash = $null
$gitCmd = Get-Command git.exe -ErrorAction SilentlyContinue
if ($gitCmd) {
    $gitRoot = Split-Path (Split-Path $gitCmd.Source -Parent) -Parent
    foreach ($cand in @("$gitRoot\bin\bash.exe", "$gitRoot\usr\bin\bash.exe")) {
        if (Test-Path $cand) { $bash = $cand; break }
    }
}
if (-not $bash -and (Test-Path "$env:ProgramFiles\Git\bin\bash.exe")) { $bash = "$env:ProgramFiles\Git\bin\bash.exe" }

$disOk = $false
if (-not $bash) {
    Write-Host "ERROR: Git for Windows' bash.exe not found; it is needed to build the Dis tree with mk." -ForegroundColor Red
} else {
    $savedPath = $env:PATH
    $env:PATH = "$BinDir;$env:PATH"
    & $bash "$ROOT/tools/verify-dis-build.sh"
    $disOk = ($LASTEXITCODE -eq 0)
    $env:PATH = $savedPath
    if ($disOk) {
        Write-Host "  Dis tree built" -ForegroundColor Green
    } else {
        Write-Host "ERROR: Dis tree build failed (see above)" -ForegroundColor Red
    }
}

# =============================================
# Build Summary
# =============================================
Write-Host ""
Write-Host "=== Build Summary ===" -ForegroundColor Cyan
Write-Host ""

$emuPath = "$ROOT\emu\Nt\o.emu.exe"
$buildOk = (Test-Path $emuPath) -and $disOk
if (Test-Path $emuPath) {
    $size = (Get-Item $emuPath).Length / 1KB
    Write-Host "SUCCESS: Emulator built at $emuPath" -ForegroundColor Green
    Write-Host "  Size: $([math]::Round($size, 1)) KB"
    Write-Host ""
    Write-Host "Run from terminal (headless, drops to Inferno shell):" -ForegroundColor Yellow
    Write-Host "  $ROOT\emu\Nt\o.emu.exe -c1 -r$ROOT sh -l"
    Write-Host ""
    Write-Host "For SDL3 GUI build, see docs\WINDOWS-BUILD.md"
} else {
    Write-Host "Emulator binary not found." -ForegroundColor Red
    Write-Host "Check build output above for errors."
}

if (Test-Path "$BinDir\limbo.exe") {
    Write-Host ""
    Write-Host "Limbo compiler: $BinDir\limbo.exe" -ForegroundColor Green
}
if (Test-Path "$BinDir\mk.exe") {
    Write-Host "mk build tool:  $BinDir\mk.exe" -ForegroundColor Green
}

Write-Host ""

# Explicit exit so $LASTEXITCODE from intermediate native commands
# (limbo/mk produce non-zero on warnings) doesn't leak as the script's
# own exit code and fail CI after a successful build.
if ($buildOk) { exit 0 } else { exit 1 }

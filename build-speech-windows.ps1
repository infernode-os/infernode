#
# build-speech-windows.ps1 -- whisper.cpp and flite for Windows x86-64.
#
# The Windows analogue of build-whisper-android.sh and
# build-flite-android.sh: the emulator's speech engine (#W,
# emu/port/devspeech.c), the one every platform has, recognises with
# whisper.cpp and speaks with flite where they are linked in.  Here they
# are built for build-windows-amd64.ps1 and build-windows-sdl3.ps1, which
# link them when they are present.  Without them #W says "stt none" and
# "tts none".
#
# flite is static libraries, as on the phones.  whisper.cpp is a DLL,
# infernode-whisper.dll, put beside o.emu.exe: the emulator has a malloc
# and free of its own (emu/port/alloc.c), and the static C++ runtime
# whisper.cpp needs allocates with the C runtime's own and frees with
# whatever free is linked: the emulator's, which stopped ("not in pools")
# as the model was loaded.  In a DLL it has a C runtime, and a heap, to
# itself.  It is made for processors with AVX2 (without, an utterance took
# five times as long), and is loaded when it is first wanted, once
# devspeech.c has seen that the processor has it.
#
# Run from an x64 Visual Studio Developer Command Prompt:
#
#   .\build-speech-windows.ps1 [-Prefix dir] [-Force]
#
# Output: $Prefix (default %USERPROFILE%\sdks\speech-windows-amd64)
#   include\whisper.h, ggml*.h, include\flite\*.h,
#   lib\flite*.lib, infernode-whisper.lib, bin\infernode-whisper.dll
#
# The sources are pinned by commit.  whisper.cpp is MIT, flite's licence
# BSD-style; both notices are put in $Prefix\licenses.  CPU only, no
# OpenMP, the static C runtime: nothing to install beside it.
#
param(
    [string]$Prefix = "$env:USERPROFILE\sdks\speech-windows-amd64",
    [string]$Src = "",
    [switch]$Force
)
$ErrorActionPreference = "Stop"

$WhisperUrl = "https://github.com/ggml-org/whisper.cpp"
$WhisperRef = "96ec4d9823e9d0211944172da35f9f29134af990"   # v1.9.6
$FliteUrl = "https://github.com/festvox/flite"
$FliteRef = "6c9f20dc915b17f5619340069889db0aa007fcdc"

if (-not $Force -and (Test-Path "$Prefix\bin\infernode-whisper.dll") -and (Test-Path "$Prefix\lib\flite.lib")) {
    Write-Host "::: whisper.cpp and flite already at $Prefix (use -Force to rebuild)"
    exit 0
}
foreach ($t in "cl.exe", "lib.exe", "git.exe") {
    if (-not (Get-Command $t -ErrorAction SilentlyContinue)) {
        Write-Host "ERROR: $t not found: run this from the x64 Native Tools Command Prompt" -ForegroundColor Red
        exit 1
    }
}
$cmake = (Get-Command cmake.exe -ErrorAction SilentlyContinue).Source
if (-not $cmake -and $env:VSINSTALLDIR) {
    $c = Join-Path $env:VSINSTALLDIR "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
    if (Test-Path $c) { $cmake = $c }
}
if (-not $cmake) { Write-Host "ERROR: cmake not found" -ForegroundColor Red; exit 1 }

if ($Src -eq "") { $Src = Join-Path $env:TEMP "infernode-speech-src" }
New-Item -ItemType Directory -Force -Path $Src, "$Prefix\lib", "$Prefix\bin", "$Prefix\include\flite", "$Prefix\licenses" | Out-Null

function Get-Source($Url, $Ref, $Dir) {
    if (-not (Test-Path "$Dir\.git")) {
        & git.exe init -q $Dir
        & git.exe -C $Dir remote add origin $Url
    }
    & git.exe -C $Dir -c advice.detachedHead=false fetch -q --depth 1 origin $Ref
    if ($LASTEXITCODE -ne 0) { throw "cannot fetch $Url $Ref" }
    & git.exe -C $Dir -c core.autocrlf=false checkout -q --force $Ref
    if ($LASTEXITCODE -ne 0) { throw "cannot check out $Ref" }
}

# ── whisper.cpp ──────────────────────────────────────────────
if ($Force -or -not (Test-Path "$Prefix\lib\whisper.lib")) {
Write-Host "=== whisper.cpp ===" -ForegroundColor Cyan
$w = "$Src\whisper"
Get-Source $WhisperUrl $WhisperRef $w
$b = "$w\build-windows-amd64"
if (Test-Path $b) { Remove-Item -Recurse -Force $b }
& $cmake -S $w -B $b -A x64 `
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POLICY_DEFAULT_CMP0091=NEW `
    "-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded" `
    -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF `
    -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF `
    "-DCMAKE_INSTALL_PREFIX=$Prefix" | Out-Host
if ($LASTEXITCODE -ne 0) { throw "whisper.cpp: cmake failed" }
& $cmake --build $b --config Release --parallel | Out-Host
if ($LASTEXITCODE -ne 0) { throw "whisper.cpp: build failed" }
& $cmake --install $b --config Release | Out-Host
if ($LASTEXITCODE -ne 0) { throw "whisper.cpp: install failed" }
Copy-Item "$w\LICENSE" "$Prefix\licenses\whisper.cpp.txt"
}

# ── flite ────────────────────────────────────────────────────
# Its own Windows projects build a DLL with one voice; these are the
# libraries its Makefiles make elsewhere, and the voices devspeech.c
# knows.
Write-Host "=== flite ===" -ForegroundColor Cyan
$f = "$Src\flite"
Get-Source $FliteUrl $FliteRef $f
$obj = "$Src\flite-obj"
if (Test-Path $obj) { Remove-Item -Recurse -Force $obj }
$cflags = @("/nologo", "/c", "/O2", "/MT", "/MP", "/w", "/DCST_AUDIO_NONE", "/D_CRT_SECURE_NO_WARNINGS",
    "/I$f\include", "/I$f\lang\usenglish", "/I$f\lang\cmulex", "/I$f\src\audio")

function Build-Lib($Name, $Files, $Extra) {
    $o = "$obj\$Name"
    New-Item -ItemType Directory -Force -Path $o | Out-Null
    # a response file: the list is longer than a command line may be
    $rsp = "$o\files.rsp"
    $Files | ForEach-Object { '"' + $_ + '"' } | Set-Content -Encoding ASCII $rsp
    & cl.exe @cflags @Extra "/Fo$o\" "@$rsp" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "${Name}: compile failed" }
    & lib.exe /nologo "/OUT:$Prefix\lib\$Name.lib" "$o\*.obj" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "${Name}: lib failed" }
}
# the files a directory's own Makefile names (SRCS and CFILES), not all it has
function Get-Sources($Dir) {
    $mk = (Get-Content -Raw "$Dir\Makefile") -replace "\\\r?\n", " "
    $names = [regex]::Matches($mk, '(?m)^\s*(?:SRCS|CFILES)\s*[:+]?=\s*(.*)$') |
        ForEach-Object { $_.Groups[1].Value -split '\s+' } | Where-Object { $_ -match '\.c$' } | Select-Object -Unique
    $names | ForEach-Object { "$Dir\$_" } | Where-Object { Test-Path $_ }
}
$core = @()
foreach ($d in "audio", "utils", "regex", "hrg", "stats", "speech", "lexicon", "synth", "wavesynth", "cg") {
    $core += Get-Sources "$f\src\$d"
}
# named there through variables: the C library's files, and the audio
# directory's (only its "none" driver; not auclient.c and auserver.c, its
# own sound server, which nothing here uses and which is Unix's)
$core += "$f\src\utils\cst_file_stdio.c"
$core += "audio.c", "au_none.c", "au_streaming.c" | ForEach-Object { "$f\src\audio\$_" }
$core = $core | Where-Object { $_ -notmatch 'au_(alsa|oss|sun|win|wince|palmos|pulseaudio|command)\.c$|cst_mmap_posix\.c$' }
if (-not ($core -match 'cst_mmap')) { $core += "$f\src\utils\cst_mmap_none.c" }
Build-Lib "flite" ($core | Select-Object -Unique) @()
foreach ($l in "usenglish", "cmulex") {
    Build-Lib "flite_$l" (Get-Sources "$f\lang\$l") @("/I$f\lang\$l")
}
# a voice is every C file of its directory
foreach ($l in "cmu_us_slt", "cmu_us_rms", "cmu_us_awb", "cmu_us_kal16") {
    Build-Lib "flite_$l" (Get-ChildItem "$f\lang\$l\*.c" | ForEach-Object { $_.FullName }) @("/I$f\lang\$l")
}
# a program that uses them, linked: a file left out is found here
$t = "$obj\linktest"
New-Item -ItemType Directory -Force -Path $t | Out-Null
@"
#include <flite.h>
cst_voice *register_cmu_us_slt(const char*), *register_cmu_us_rms(const char*);
cst_voice *register_cmu_us_awb(const char*), *register_cmu_us_kal16(const char*);
int main(void){
	cst_voice *v[4]; int i;
	flite_init();
	v[0] = register_cmu_us_slt(0); v[1] = register_cmu_us_rms(0);
	v[2] = register_cmu_us_awb(0); v[3] = register_cmu_us_kal16(0);
	for(i = 0; i < 4; i++){
		cst_wave *w = flite_text_to_wave("Hello there.", v[i]);
		if(w == 0 || cst_wave_num_samples(w) < 4000) return 1;
		printf("%s: %d samples at %d\n", v[i]->name, cst_wave_num_samples(w), cst_wave_sample_rate(w));
	}
	return 0;
}
"@ | Set-Content -Encoding ASCII "$t\t.c"
$fl = "flite_cmu_us_slt", "flite_cmu_us_rms", "flite_cmu_us_awb", "flite_cmu_us_kal16", "flite_usenglish", "flite_cmulex", "flite" |
    ForEach-Object { "$Prefix\lib\$_.lib" }
& cl.exe /nologo /MT /w "/I$f\include" "/Fo$t\" "/Fe$t\t.exe" "$t\t.c" @fl | Out-Host
if ($LASTEXITCODE -ne 0) { throw "flite: the libraries do not link" }
& "$t\t.exe" | Out-Host
if ($LASTEXITCODE -ne 0) { throw "flite: no sound made" }
Copy-Item "$f\include\*.h" "$Prefix\include\flite\"

# ── the DLL ──────────────────────────────────────────────────
# What devspeech.c calls, and no more, is exported.
Write-Host "=== infernode-whisper.dll ===" -ForegroundColor Cyan
$d = "$obj\dll"
New-Item -ItemType Directory -Force -Path $d | Out-Null
@"
LIBRARY infernode-whisper
EXPORTS
	whisper_context_default_params
	whisper_free
	whisper_full
	whisper_full_default_params
	whisper_full_get_segment_text
	whisper_full_get_token_id
	whisper_full_get_token_p
	whisper_full_n_segments
	whisper_full_n_tokens
	whisper_init_from_file_with_params
	whisper_log_set
	whisper_token_eot
"@ | Set-Content -Encoding ASCII "$d\whisper.def"
$wl = "whisper", "ggml", "ggml-cpu", "ggml-base" | ForEach-Object { "$Prefix\lib\$_.lib" }
& link.exe /nologo /DLL "/DEF:$d\whisper.def" "/OUT:$Prefix\bin\infernode-whisper.dll" `
    "/IMPLIB:$Prefix\lib\infernode-whisper.lib" @wl advapi32.lib | Out-Host
if ($LASTEXITCODE -ne 0) { throw "infernode-whisper.dll: link failed" }
Copy-Item "$f\COPYING" "$Prefix\licenses\flite.txt"
Get-ChildItem "$Prefix\bin\*.dll" | Format-Table Name, Length | Out-Host
Write-Host "::: whisper.cpp and flite for Windows x86-64 at $Prefix" -ForegroundColor Green
exit 0

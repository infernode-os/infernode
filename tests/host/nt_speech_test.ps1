#Requires -Version 5.1
<#
.SYNOPSIS
    The emulator's own speech engine (#W, speech(3)) on Windows.

.DESCRIPTION
    tests\host\nt_speech_test.ps1 [-Emu PATH] [-Root DIR] [-Fetch]

    -Root another tree than this one, as an unpacked package is, with the
    voice add-on (tools\package-voice-windows.ps1) unpacked over it.

    The engine every platform has (emu/port/devspeech.c, whisper.cpp and
    flite), built by build-speech-windows.ps1:

     - ctl says stt whisper and tts flite, the four voices are listed, a
       sentence is said (more than a second of sound, not silence);
     - with a model in lib\speech\models (-Fetch gets ggml-tiny.en.bin by
       speechmodel(1), which checks it) the engine's own sentence is heard
       back as its words, under -c0 and -c1.  With whisper.cpp linked into
       the emulator the load of the model ended it ("alloc:D2B ... not in
       pools": the C++ runtime's memory given to the emulator's free);
     - the same from a root whose name is not ASCII (the model was looked
       for in the ANSI code page);
     - with no infernode-whisper.dll beside it the emulator starts, speaks,
       and refuses to listen saying which file is missing.

    Exit 0 on success, 1 on a failure, 77 with no emulator, or one built
    without the engine.
#>
param([string]$Emu = "", [string]$Root = "", [switch]$Fetch)

$ErrorActionPreference = "Stop"
if ($Root -eq "") { $Root = "$PSScriptRoot\..\.." }
$Root = (Resolve-Path $Root).Path
if ($Emu -eq "") { $Emu = "$Root\emu\Nt\o.emu.exe" }
if (-not (Test-Path $Emu)) { Write-Host "nt_speech_test: SKIP (no $Emu)"; exit 77 }
if (-not (Test-Path "$Root\dis\sh.dis")) { Write-Host "nt_speech_test: SKIP (no dis\sh.dis)"; exit 77 }
$Emu = (Resolve-Path $Emu).Path

$script:rc = 0
function Pass($m) { Write-Host "PASS: $m" }
function Fail($m) { Write-Host "FAIL: $m"; $script:rc = 1 }

# the emulator run on a script of the Inferno shell's; its output, both streams
function Invoke-Emu([string]$Exe, [string]$R, [string]$Jit, [string]$Cmd, [int]$Seconds = 90) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = "$Jit `"-r$R`" /dis/sh.dis -c `"$Cmd; echo halt > /dev/sysctl`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($Seconds * 1000)) { $p.Kill(); $p.WaitForExit(); return "TIMED OUT`n" + $o.Result + $e.Result }
    $p.WaitForExit()
    return $o.Result + $e.Result
}

$T = "ntspeech-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
$dir = "$Root\tmp\$T"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$sentence = "The quick brown fox jumps over the lazy dog."
$say = "{echo $sentence >[1=0]; cat} <> '#W/tts' > /tmp/said.raw"
$hear = "cat '#W/text' > /tmp/text & sleep 1; echo start > '#W/ctl'; cat /tmp/said.raw > '#W/audio'; echo end > '#W/ctl'; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {if {! ftest -s /tmp/text} {sleep 2}}; cat /tmp/text"
$bind = "load std; bind -c /tmp/$T /tmp"
$junction = $null
try {
    $o = Invoke-Emu $Emu $Root "-c1" "$bind; cat '#W/ctl'; echo voices; cat '#W/voices'; $say"
    if ($o -match '(?m)^stt none' -or $o -match '(?m)^tts none') {
        Write-Host "nt_speech_test: SKIP (built without the engine: build-speech-windows.ps1)"
        exit 77
    }
    if ($o -match '(?m)^stt whisper' -and $o -match '(?m)^tts flite') { Pass "ctl: stt whisper, tts flite" } else { Fail "ctl: $o" }
    if (@("slt", "rms", "awb", "kal16" | Where-Object { $o -match "(?m)^$_\s*$" }).Count -eq 4) { Pass "the four voices listed" } else { Fail "voices: $o" }

    $b = if (Test-Path "$dir\said.raw") { [IO.File]::ReadAllBytes("$dir\said.raw") } else { [byte[]]@() }
    $peak = 0
    for ($i = 0; $i + 1 -lt $b.Length; $i += 16) { $v = [Math]::Abs([int][BitConverter]::ToInt16($b, $i)); if ($v -gt $peak) { $peak = $v } }
    if ($b.Length -gt 32000 -and $peak -gt 2000) { Pass "a sentence said: $($b.Length / 32000.0) s, peak $peak" } else { Fail "said $($b.Length) bytes, peak $peak" }

    $models = "$Root\lib\speech\models"
    if ($Fetch -and -not (Test-Path "$models\ggml-tiny.en.bin") -and -not (Test-Path "$models\ggml-base.en.bin")) {
        Write-Host (Invoke-Emu $Emu $Root "-c1" "load std; ndb/cs; speechmodel ggml-tiny.en.bin" 300)
    }
    $model = "ggml-tiny.en.bin", "ggml-base.en.bin" | Where-Object { Test-Path "$models\$_" } | Select-Object -First 1
    if (-not $model) {
        Write-Host "SKIP: recognition (no model in lib\speech\models; -Fetch gets one)"
        $o = Invoke-Emu $Emu $Root "-c1" "$bind; echo start > '#W/ctl'"
        if ($o -match 'no recognition model') { Pass "no model: said so" } else { Fail "no model: $o" }
    } else {
        $junction = Join-Path $env:TEMP ("Jos" + [char]0xE9 + " " + [char]0x674E + " " + $T)
        New-Item -ItemType Junction -Path $junction -Target $Root | Out-Null
        foreach ($c in @(@("-c0", $Root, "-c0"), @("-c1", $Root, "-c1"), @("-c1", $junction, "a root not ASCII"))) {
            Remove-Item "$dir\text" -ErrorAction SilentlyContinue
            $o = Invoke-Emu $Emu $c[1] $c[0] "$bind; echo model $model > '#W/ctl'; $hear"
            if ($o -match 'final confidence=\S+ the quick brown fox jumps over the lazy dog') { Pass "$($c[2]): its own sentence heard back" }
            else { Fail "$($c[2]): $o" }
        }

        # the emulator with no DLL beside it
        Copy-Item $Emu "$dir\o.emu.exe"
        foreach ($d in Get-ChildItem (Split-Path $Emu) -Filter *.dll) { if ($d.Name -ne "infernode-whisper.dll") { Copy-Item $d.FullName $dir } }
        Remove-Item "$dir\said.raw" -ErrorAction SilentlyContinue
        $o = Invoke-Emu "$dir\o.emu.exe" $Root "-c1" "$bind; $say; echo model $model > '#W/ctl'; echo start > '#W/ctl'"
        if ($o -match 'infernode-whisper\.dll is not beside the emulator' -and (Test-Path "$dir\said.raw") -and (Get-Item "$dir\said.raw").Length -gt 32000) {
            Pass "no infernode-whisper.dll: it speaks, and says why it cannot listen"
        } else { Fail "no DLL: $o" }
    }
} finally {
    # the junction itself, not what it leads to
    if ($junction -and (Test-Path $junction)) { [IO.Directory]::Delete($junction) }
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
}
exit $script:rc

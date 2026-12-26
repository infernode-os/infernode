#Requires -Version 5.1
#
# package-voice-windows.ps1 -- the Windows voice add-on, a zip unpacked
# over an InferNode (or Xenith) folder of the same version.
#
#	tools\package-voice-windows.ps1 -Version V [-SpeechDir dir] [-Out dir]
#
# The desktop packages are built without the speech engine (#W, speech(3)).
# This has what that leaves out: o.emu.exe built with it
# (build-speech-windows.ps1, then build-windows-sdl3.ps1),
# infernode-whisper.dll, and the notices of whisper.cpp and flite.  No
# model: one is fetched in Settings, Speech.  An emulator goes with the
# dis\ it was built beside, so the version is in the name and in VOICE.txt.
#
param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$SpeechDir = "",
    [string]$Out = "."
)
$ErrorActionPreference = "Stop"
$Root = (Resolve-Path "$PSScriptRoot\..").Path
if ($SpeechDir -eq "") { $SpeechDir = if ($env:SPEECH_PREFIX) { $env:SPEECH_PREFIX } else { "$env:USERPROFILE\sdks\speech-windows-amd64" } }
$emu = "$Root\emu\Nt\o.emu.exe"
$files = $emu, "$Root\emu\Nt\infernode-whisper.dll", "$SpeechDir\licenses\whisper.cpp.txt", "$SpeechDir\licenses\flite.txt"
foreach ($f in $files) { if (-not (Test-Path $f)) { throw "package-voice-windows: no $f" } }

# an emulator built without the engine does not name the DLL
$text = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($emu))
if (-not $text.Contains("infernode-whisper.dll")) { throw "package-voice-windows: $emu was built without the speech engine" }

$name = "infernode-$Version-windows-amd64-voice"
$stage = Join-Path (Resolve-Path $Out).Path $name
if (Test-Path $stage) { throw "package-voice-windows: $stage is there already" }
New-Item -ItemType Directory -Path "$stage\licenses\voice" | Out-Null
Copy-Item $emu, "$Root\emu\Nt\infernode-whisper.dll" $stage
Copy-Item "$SpeechDir\licenses\whisper.cpp.txt", "$SpeechDir\licenses\flite.txt" "$stage\licenses\voice"
Set-Content -Encoding ASCII -Path "$stage\VOICE.txt" -Value @"
InferNode voice for Windows, version $Version

For the InferNode $Version GUI download (or Xenith $Version), no other version.

1. Close InferNode.
2. Unpack this zip into the InferNode folder, the one with InferNode.exe
   in it, and let it replace o.emu.exe.
3. Double-click setup-windows.bat there, so that Windows does not block
   the new files.
4. Start InferNode. It can speak now. To have it listen, open Settings,
   Speech, and fetch a recognition model (78 or 148 MB).

Listening needs a processor with AVX2 (most since 2013). What you say is
recognised on this computer and sent nowhere for it.
"@
Compress-Archive -Path "$stage\*" -DestinationPath "$stage.zip" -CompressionLevel Optimal
Write-Host "Archive: $stage.zip ($([math]::Round((Get-Item "$stage.zip").Length / 1MB, 1)) MB)"

$ErrorActionPreference = "Stop"

$repoDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("thumbme-test-" + [System.Guid]::NewGuid().ToString("N"))

try {
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    $binDir = Join-Path $tempDir "bin"
    New-Item -ItemType Directory -Path $binDir -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoDir "dot_local\private_bin\thumbme.cmd") -Destination (Join-Path $binDir "thumbme.cmd")
    Copy-Item -LiteralPath (Join-Path $repoDir "dot_local\private_bin\executable_thumbme.mjs") -Destination (Join-Path $binDir "thumbme.mjs")
    $thumbmeCmd = Join-Path $binDir "thumbme.cmd"
    $videoDir = Join-Path $tempDir "videos"
    $outDir = Join-Path $tempDir "out"
    New-Item -ItemType Directory -Path $videoDir -Force | Out-Null

    # 30s test video with a solid black interval from 7s to 12s (covering shot 2 of a 2x2 grid at t=12s, and shot 1/2 of 3x1 at t=7.5s)
    $sampleVideo = Join-Path $videoDir "clip_50%_test.mp4"
    & ffmpeg -y -hide_banner -loglevel error `
        -f lavfi -i "testsrc2=size=640x360:rate=25:duration=30,drawbox=x=0:y=0:w=iw:h=ih:color=black@1:t=fill:enable='between(t,9.0,11.0)'" `
        -f lavfi -i "sine=frequency=440:duration=30" `
        -g 25 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -b:a 96k $sampleVideo
    if ($LASTEXITCODE -ne 0) {
        throw "ffmpeg failed to generate sample test video."
    }

    # 1. Default ThumbnailMe.ini-equivalent output next to input video as <stem>.jpg
    & $thumbmeCmd $sampleVideo
    if ($LASTEXITCODE -ne 0) {
        throw "thumbme.cmd failed on default invocation."
    }

    $defaultOut = Join-Path $videoDir "clip_50%_test.jpg"
    if (-not (Test-Path -LiteralPath $defaultOut)) {
        throw "Expected default output next to video: $defaultOut"
    }

    $idOut = (& magick identify -format "%m %w %Q" $defaultOut | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw "magick identify failed on default output."
    }
    if ($idOut -ne "JPEG 1920 80") {
        throw "Unexpected default output properties: '$idOut' (expected 'JPEG 1920 80')."
    }

    # 2. Verify --skip-existing preserves existing file timestamp/content
    $beforeWrite = (Get-Item -LiteralPath $defaultOut).LastWriteTimeUtc
    Start-Sleep -Milliseconds 100
    & $thumbmeCmd --skip-existing $sampleVideo
    if ($LASTEXITCODE -ne 0) {
        throw "thumbme.cmd --skip-existing failed."
    }
    $afterWrite = (Get-Item -LiteralPath $defaultOut).LastWriteTimeUtc
    if ($afterWrite -ne $beforeWrite) {
        throw "--skip-existing overwrote an existing output file."
    }

    # 3. Verify blank_skip=0.80 skips solid black frame (at t=10s for 2x1 grid of 30s video: step=10s -> shot 1 at t=10s is black)
    $blankSkippedOut = Join-Path $tempDir "blank_skipped.png"
    $blankKeptOut = Join-Path $tempDir "blank_kept.png"
    & $thumbmeCmd --columns 2 --rows 1 --width 640 --gap 0 --format png --no-info --no-timestamp -b 0.80 -o $blankSkippedOut $sampleVideo
    if ($LASTEXITCODE -ne 0) { throw "thumbme.cmd failed for blank-skip enabled test." }
    & $thumbmeCmd --columns 2 --rows 1 --width 640 --gap 0 --format png --no-info --no-timestamp -b 2.0 -o $blankKeptOut $sampleVideo
    if ($LASTEXITCODE -ne 0) { throw "thumbme.cmd failed for blank-skip disabled test." }

    $keptMean = [double](& magick $blankKeptOut -crop 320x180+0+0 +repage -colorspace Gray -format "%[fx:mean]" info: | Out-String).Trim()
    $skippedMean = [double](& magick $blankSkippedOut -crop 320x180+0+0 +repage -colorspace Gray -format "%[fx:mean]" info: | Out-String).Trim()
    if ($keptMean -gt 0.05) {
        throw "Expected left tile to be black with -b 2.0, got mean=$keptMean."
    }
    if ($skippedMean -lt 0.20) {
        throw "Expected blank_skip=0.80 to skip black tile at t=10s, got mean=$skippedMean."
    }

    # 4. Directory input + --out-dir + --suffix + --title
    & $thumbmeCmd --columns 2 --rows 2 --width 800 --out-dir $outDir --suffix "_s" --title "Custom Title" $videoDir
    if ($LASTEXITCODE -ne 0) {
        throw "thumbme.cmd failed on directory + --out-dir invocation."
    }
    $dirOut = Join-Path $outDir "clip_50%_test_s.jpg"
    if (-not (Test-Path -LiteralPath $dirOut)) {
        throw "Expected directory mode output: $dirOut"
    }
    $dirId = (& magick identify -format "%m %w" $dirOut | Out-String).Trim()
    if ($dirId -ne "JPEG 800") {
        throw "Unexpected directory mode output properties: '$dirId' (expected 'JPEG 800')."
    }

    Write-Information "thumbme Windows tests passed." -InformationAction Continue
}
finally {
    if (Test-Path -LiteralPath $tempDir) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

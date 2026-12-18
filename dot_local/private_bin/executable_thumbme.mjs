#!/usr/bin/env node
// thumbme — generate video contact sheets matching ThumbnailMe.ini defaults.
//
// Cross-platform (Windows + WSL/Linux). Zero external npm dependencies (Node 18+).
// Uses ffprobe + ffmpeg (fast keyframe seeking + blank-frame skipping) and
// ImageMagick (IM7 `magick` or IM6 `convert`) for typography and grid layout.

import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawn, spawnSync } from 'node:child_process'
import { parseArgs } from 'node:util'

const DEFAULTS = Object.freeze({
  columns: 6,
  rows: 6,
  width: 1920,
  gap: 1,
  format: 'jpeg',
  quality: 80,
  blankSkip: 0.80,
  title: '',
  background: '#000000',
  infoVisibility: 'shown',
  timestampVisibility: 'shown',
  infoFont: 'Century Gothic',
  timestampFont: 'Century Gothic',
  infoLocation: 4,
  timestampLocation: 2,
  infoSize: 12,
  timestampSize: 10,
  infoColor: '#ffffff',
  timestampColor: '#ffffff',
  shadowColor: '#000000',
  suffix: '',
  existingPolicy: 'overwrite',
  directoryRecursion: 'flat',
  concurrency: Math.min(8, Math.max(2, os.cpus().length)),
})

const VIDEO_EXTENSIONS = new Set([
  '.mp4', '.mkv', '.avi', '.mov', '.wmv', '.webm', '.flv', '.m4v',
  '.mpg', '.mpeg', '.ts', '.m2ts', '.3gp', '.ogv', '.vob', '.asf',
  '.rmvb', '.divx', '.f4v',
])

const FORMAT_EXTENSIONS = Object.freeze({
  jpeg: '.jpg',
  jpg: '.jpg',
  png: '.png',
  webp: '.webp',
})

const TIMESTAMP_GRAVITY = Object.freeze({
  1: { gravity: 'SouthWest', textOffset: '+5+3', shadowOffset: '+6+2' },
  2: { gravity: 'SouthEast', textOffset: '+5+3', shadowOffset: '+4+2' },
  3: { gravity: 'NorthEast', textOffset: '+5+3', shadowOffset: '+4+4' },
  4: { gravity: 'NorthWest', textOffset: '+5+3', shadowOffset: '+6+4' },
})

const HEADER_PLACEMENT = Object.freeze({
  1: { edge: 'bottom', align: 'West' },
  2: { edge: 'bottom', align: 'East' },
  3: { edge: 'top', align: 'East' },
  4: { edge: 'top', align: 'West' },
})

const BLANK_LUMA_WINDOW = 21 // [v - 10, v + 10]
const MAX_BLANK_RETRIES = 4
const MAX_SINGLE_CMD_CHARS = 20000

const USAGE = `Usage: thumbme [options] <video-or-dir>...

Generate video contact sheets matching ThumbnailMe.ini defaults:
  6x6 grid, 1920px wide, 1px black gap, JPEG Q80, blank-skip 0.80,
  Century Gothic 12pt upper-left metadata + 10pt lower-right timestamps.

Output defaults to <video-stem>.jpg next to each input video.

Options:
  -o, --output <path>            Output file (single input) or directory
      --out-dir <dir>            Explicit output directory
      --suffix <str>             Filename suffix before extension (default: "")
  -c, --columns <n>              Grid columns (default: ${DEFAULTS.columns})
  -r, --rows <n>                 Grid rows (default: ${DEFAULTS.rows})
  -w, --width <px>               Output width in pixels (default: ${DEFAULTS.width})
  -g, --gap <px>                 Gap between thumbnails in pixels (default: ${DEFAULTS.gap})
  -f, --format <jpeg|png|webp>   Output format (default: ${DEFAULTS.format})
  -q, --quality <1-100>          Compression quality (default: ${DEFAULTS.quality})
  -b, --blank-skip <0..1+>       Skip blank frames threshold; >1 disables (default: ${DEFAULTS.blankSkip})
  -T, --title <text>             Additional title line in header
      --background <color>       Background color (default: ${DEFAULTS.background})
      --no-info                  Hide metadata header
      --no-timestamp             Hide per-tile timestamps
      --info-font <font>         Header font name or file path (default: ${DEFAULTS.infoFont})
      --timestamp-font <font>    Timestamp font name or file path (default: ${DEFAULTS.timestampFont})
      --info-location <1-4>      1=BL 2=BR 3=TR 4=TL (default: ${DEFAULTS.infoLocation})
      --timestamp-location <1-4> 1=BL 2=BR 3=TR 4=TL (default: ${DEFAULTS.timestampLocation})
      --info-size <pt>           Header font size in pt (default: ${DEFAULTS.infoSize})
      --timestamp-size <pt>      Timestamp font size in pt (default: ${DEFAULTS.timestampSize})
      --info-color <color>       Header text color (default: ${DEFAULTS.infoColor})
      --timestamp-color <color>  Timestamp text color (default: ${DEFAULTS.timestampColor})
      --shadow-color <color>     Timestamp shadow color (default: ${DEFAULTS.shadowColor})
      --skip-existing            Skip videos whose output image already exists
  -R, --recursive                Recurse into subdirectories when given a directory
  -j, --jobs <n>                 Parallel ffmpeg frame-extraction workers (default: ${DEFAULTS.concurrency})
  -h, --help                     Show this help
`

function die(message, exitCode = 1) {
  console.error(`thumbme: ${message}`)
  process.exit(exitCode)
}

function parsePositiveInt(raw, flagName, min = 1) {
  const value = Number.parseInt(raw, 10)
  if (!Number.isInteger(value) || value < min || String(value) !== String(raw).trim()) {
    die(`invalid ${flagName}: ${raw} (expected integer >= ${min})`, 2)
  }
  return value
}

function parseNonNegativeFloat(raw, flagName) {
  const value = Number.parseFloat(raw)
  if (!Number.isFinite(value) || value < 0) {
    die(`invalid ${flagName}: ${raw} (expected number >= 0)`, 2)
  }
  return value
}

function parseLocation(raw, flagName) {
  const value = parsePositiveInt(raw, flagName, 1)
  if (value > 4) {
    die(`invalid ${flagName}: ${raw} (expected 1..4)`, 2)
  }
  return value
}

function parseCli(argv) {
  let parsed
  try {
    parsed = parseArgs({
      args: argv,
      allowPositionals: true,
      options: {
        help: { type: 'boolean', short: 'h', default: false },
        output: { type: 'string', short: 'o' },
        'out-dir': { type: 'string' },
        suffix: { type: 'string' },
        columns: { type: 'string', short: 'c' },
        rows: { type: 'string', short: 'r' },
        width: { type: 'string', short: 'w' },
        gap: { type: 'string', short: 'g' },
        format: { type: 'string', short: 'f' },
        quality: { type: 'string', short: 'q' },
        'blank-skip': { type: 'string', short: 'b' },
        title: { type: 'string', short: 'T' },
        background: { type: 'string' },
        'no-info': { type: 'boolean', default: false },
        'no-timestamp': { type: 'boolean', default: false },
        'info-font': { type: 'string' },
        'timestamp-font': { type: 'string' },
        'info-location': { type: 'string' },
        'timestamp-location': { type: 'string' },
        'info-size': { type: 'string' },
        'timestamp-size': { type: 'string' },
        'info-color': { type: 'string' },
        'timestamp-color': { type: 'string' },
        'shadow-color': { type: 'string' },
        'skip-existing': { type: 'boolean', default: false },
        recursive: { type: 'boolean', short: 'R', default: false },
        jobs: { type: 'string', short: 'j' },
      },
    })
  } catch (err) {
    die(`${err.message}\nRun 'thumbme --help' for usage.`, 2)
  }

  const opts = parsed.values
  if (opts.help) {
    process.stdout.write(USAGE)
    process.exit(0)
  }

  if (parsed.positionals.length === 0) {
    die("missing input video or directory.\nRun 'thumbme --help' for usage.", 2)
  }

  if (opts.output && opts['out-dir']) {
    die('cannot combine --output and --out-dir.', 2)
  }

  const formatRaw = (opts.format ?? DEFAULTS.format).toLowerCase()
  if (!Object.hasOwn(FORMAT_EXTENSIONS, formatRaw)) {
    die(`unsupported --format: ${formatRaw} (expected jpeg, png, or webp)`, 2)
  }

  const quality = opts.quality !== undefined ? parsePositiveInt(opts.quality, '--quality', 1) : DEFAULTS.quality
  if (quality > 100) {
    die(`invalid --quality: ${opts.quality} (expected 1..100)`, 2)
  }

  return {
    inputs: parsed.positionals,
    output: opts.output ?? null,
    outDir: opts['out-dir'] ?? null,
    suffix: opts.suffix ?? DEFAULTS.suffix,
    columns: opts.columns !== undefined ? parsePositiveInt(opts.columns, '--columns', 1) : DEFAULTS.columns,
    rows: opts.rows !== undefined ? parsePositiveInt(opts.rows, '--rows', 1) : DEFAULTS.rows,
    width: opts.width !== undefined ? parsePositiveInt(opts.width, '--width', 64) : DEFAULTS.width,
    gap: opts.gap !== undefined ? parsePositiveInt(opts.gap, '--gap', 0) : DEFAULTS.gap,
    format: formatRaw === 'jpg' ? 'jpeg' : formatRaw,
    quality,
    blankSkip: opts['blank-skip'] !== undefined ? parseNonNegativeFloat(opts['blank-skip'], '--blank-skip') : DEFAULTS.blankSkip,
    title: opts.title ?? DEFAULTS.title,
    background: opts.background ?? DEFAULTS.background,
    infoVisibility: opts['no-info'] ? 'hidden' : DEFAULTS.infoVisibility,
    timestampVisibility: opts['no-timestamp'] ? 'hidden' : DEFAULTS.timestampVisibility,
    infoFont: opts['info-font'] ?? DEFAULTS.infoFont,
    timestampFont: opts['timestamp-font'] ?? DEFAULTS.timestampFont,
    infoLocation: opts['info-location'] !== undefined ? parseLocation(opts['info-location'], '--info-location') : DEFAULTS.infoLocation,
    timestampLocation: opts['timestamp-location'] !== undefined ? parseLocation(opts['timestamp-location'], '--timestamp-location') : DEFAULTS.timestampLocation,
    infoSize: opts['info-size'] !== undefined ? parsePositiveInt(opts['info-size'], '--info-size', 4) : DEFAULTS.infoSize,
    timestampSize: opts['timestamp-size'] !== undefined ? parsePositiveInt(opts['timestamp-size'], '--timestamp-size', 4) : DEFAULTS.timestampSize,
    infoColor: opts['info-color'] ?? DEFAULTS.infoColor,
    timestampColor: opts['timestamp-color'] ?? DEFAULTS.timestampColor,
    shadowColor: opts['shadow-color'] ?? DEFAULTS.shadowColor,
    existingPolicy: opts['skip-existing'] ? 'skip' : DEFAULTS.existingPolicy,
    directoryRecursion: opts.recursive ? 'recursive' : DEFAULTS.directoryRecursion,
    concurrency: opts.jobs !== undefined ? parsePositiveInt(opts.jobs, '--jobs', 1) : DEFAULTS.concurrency,
  }
}

function checkCommand(command, args = ['-version']) {
  const res = spawnSync(command, args, { encoding: 'utf8', windowsHide: true })
  return !res.error && res.status === 0
}

function detectToolchain() {
  if (!checkCommand('ffmpeg', ['-version'])) {
    die('ffmpeg not found on PATH.')
  }
  if (!checkCommand('ffprobe', ['-version'])) {
    die('ffprobe not found on PATH.')
  }
  if (checkCommand('magick', ['-version'])) {
    return { magickCmd: 'magick', magickFlavor: 'im7' }
  }
  if (checkCommand('convert', ['-version'])) {
    return { magickCmd: 'convert', magickFlavor: 'im6' }
  }
  die('ImageMagick not found on PATH (expected `magick` or `convert`).')
}

let cachedFontNames = null
function listImageMagickFonts(magickCmd) {
  if (cachedFontNames !== null) {
    return cachedFontNames
  }
  const res = spawnSync(magickCmd, ['-list', 'font'], { encoding: 'utf8', windowsHide: true })
  const fonts = new Set()
  if (!res.error && res.status === 0 && res.stdout) {
    for (const line of res.stdout.split(/\r?\n/)) {
      const match = line.match(/^\s*Font:\s*(.+?)\s*$/)
      if (match) {
        fonts.add(match[1])
      }
    }
  }
  cachedFontNames = fonts
  return fonts
}

function toImageMagickPath(filePath) {
  return filePath.replace(/\\/g, '/')
}

function resolveFont(fontSpec, magickCmd) {
  if (!fontSpec) {
    return null
  }
  if (fs.existsSync(fontSpec)) {
    return toImageMagickPath(path.resolve(fontSpec))
  }

  const normalized = fontSpec.trim()
  if (normalized.toLowerCase() === 'century gothic') {
    const fileCandidates = process.platform === 'win32'
      ? ['C:/Windows/Fonts/gothic.ttf', 'C:/Windows/Fonts/GOTHIC.TTF']
      : ['/mnt/c/Windows/Fonts/gothic.ttf', '/mnt/c/Windows/Fonts/GOTHIC.TTF']
    for (const candidate of fileCandidates) {
      if (fs.existsSync(candidate)) {
        return candidate
      }
    }
  }

  const installed = listImageMagickFonts(magickCmd)
  const hyphenated = normalized.replace(/\s+/g, '-')
  if (installed.has(normalized)) {
    return normalized
  }
  if (installed.has(hyphenated)) {
    return hyphenated
  }

  if (normalized.toLowerCase() === 'century gothic') {
    for (const fallback of ['Century-Gothic', 'URW-Gothic-Book', 'DejaVu-Sans', 'Liberation-Sans']) {
      if (installed.has(fallback)) {
        return fallback
      }
    }
    return null
  }

  return hyphenated
}

function collectInputFiles(inputs, recursion) {
  const collected = []
  const walkDir = (dirPath) => {
    const entries = fs.readdirSync(dirPath, { withFileTypes: true })
      .sort((a, b) => a.name.localeCompare(b.name))
    for (const entry of entries) {
      const fullPath = path.join(dirPath, entry.name)
      if (entry.isDirectory()) {
        if (recursion === 'recursive') {
          walkDir(fullPath)
        }
        continue
      }
      if (!entry.isFile()) {
        continue
      }
      if (VIDEO_EXTENSIONS.has(path.extname(entry.name).toLowerCase())) {
        collected.push(fullPath)
      }
    }
  }

  for (const rawInput of inputs) {
    if (!fs.existsSync(rawInput)) {
      die(`input not found: ${rawInput}`)
    }
    const stat = fs.statSync(rawInput)
    if (stat.isDirectory()) {
      walkDir(rawInput)
      continue
    }
    if (stat.isFile()) {
      collected.push(rawInput)
      continue
    }
    die(`unsupported input type: ${rawInput}`)
  }

  if (collected.length === 0) {
    die('no video files found in the specified input(s).')
  }
  return collected
}

function resolveOutputPath(inputPath, config, totalInputs) {
  const ext = FORMAT_EXTENSIONS[config.format]
  const stem = path.basename(inputPath, path.extname(inputPath))
  const fileName = `${stem}${config.suffix}${ext}`

  if (config.outDir) {
    return path.join(config.outDir, fileName)
  }

  if (config.output) {
    const endsWithSep = config.output.endsWith('/') || config.output.endsWith('\\')
    const existsAsDir = fs.existsSync(config.output) && fs.statSync(config.output).isDirectory()
    if (totalInputs === 1 && !endsWithSep && !existsAsDir) {
      return config.output
    }
    return path.join(config.output, fileName)
  }

  return path.join(path.dirname(inputPath), fileName)
}

function parseRatio(raw) {
  if (!raw || raw === 'N/A' || raw === '0:1' || raw === '0/1') {
    return null
  }
  const parts = String(raw).split(/[:/]/)
  if (parts.length !== 2) {
    return null
  }
  const num = Number.parseFloat(parts[0])
  const den = Number.parseFloat(parts[1])
  if (!Number.isFinite(num) || !Number.isFinite(den) || num <= 0 || den <= 0) {
    return null
  }
  return num / den
}

function extractRotation(stream) {
  if (stream.tags && stream.tags.rotate !== undefined) {
    const rot = Number.parseInt(stream.tags.rotate, 10)
    if (Number.isFinite(rot)) {
      return rot
    }
  }
  for (const sideData of stream.side_data_list ?? []) {
    if (sideData.rotation !== undefined) {
      const rot = Number.parseInt(sideData.rotation, 10)
      if (Number.isFinite(rot)) {
        return rot
      }
    }
  }
  return 0
}

function probeVideo(inputPath) {
  const res = spawnSync(
    'ffprobe',
    ['-v', 'quiet', '-print_format', 'json', '-show_format', '-show_streams', inputPath],
    { encoding: 'utf8', windowsHide: true },
  )
  if (res.error || res.status !== 0) {
    throw new Error(`ffprobe failed for ${inputPath}: ${(res.stderr || res.error?.message || '').trim()}`)
  }

  const data = JSON.parse(res.stdout)
  const streams = data.streams ?? []
  const format = data.format ?? {}

  const video =
    streams.find((s) => s.codec_type === 'video' && s.disposition?.attached_pic !== 1) ??
    streams.find((s) => s.codec_type === 'video')
  if (!video) {
    throw new Error(`no video stream found in ${inputPath}`)
  }

  const audio = streams.find((s) => s.codec_type === 'audio') ?? null
  const fileSize = fs.statSync(inputPath).size

  const durationCandidates = [format.duration, video.duration]
  let durationSec = NaN
  for (const candidate of durationCandidates) {
    const parsed = Number.parseFloat(candidate)
    if (Number.isFinite(parsed) && parsed > 0) {
      durationSec = parsed
      break
    }
  }
  if (!Number.isFinite(durationSec) || durationSec <= 0) {
    throw new Error(`could not determine duration for ${inputPath}`)
  }

  const rawWidth = Number(video.width)
  const rawHeight = Number(video.height)
  if (!Number.isFinite(rawWidth) || !Number.isFinite(rawHeight) || rawWidth <= 0 || rawHeight <= 0) {
    throw new Error(`invalid video dimensions (${video.width}x${video.height}) in ${inputPath}`)
  }

  const sar = parseRatio(video.sample_aspect_ratio) ?? 1
  const rotation = extractRotation(video)
  let displayWidth = rawWidth * sar
  let displayHeight = rawHeight
  if (Math.abs(rotation) % 180 === 90) {
    ;[displayWidth, displayHeight] = [displayHeight, displayWidth]
  }

  const formatBitrate = Number.parseFloat(format.bit_rate)
  const avgBitrateBps = Number.isFinite(formatBitrate) && formatBitrate > 0
    ? formatBitrate
    : (fileSize * 8) / durationSec

  const fps = parseRatio(video.avg_frame_rate) ?? parseRatio(video.r_frame_rate)

  return {
    fileName: path.basename(inputPath),
    fileSize,
    durationSec,
    avgBitrateKbps: Math.round(avgBitrateBps / 1000),
    rawWidth,
    rawHeight,
    displayWidth,
    displayHeight,
    videoCodec: video.codec_name ?? 'unknown',
    pixFmt: video.pix_fmt ?? '',
    fps,
    audio,
  }
}

function formatDuration(seconds) {
  const total = Math.max(0, Math.floor(seconds))
  const h = Math.floor(total / 3600)
  const m = Math.floor((total % 3600) / 60)
  const s = total % 60
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`
}

function formatHumanBytes(bytes) {
  if (bytes >= 1024 ** 3) {
    return `${(bytes / 1024 ** 3).toFixed(2)} GiB`
  }
  if (bytes >= 1024 ** 2) {
    return `${(bytes / 1024 ** 2).toFixed(2)} MiB`
  }
  if (bytes >= 1024) {
    return `${(bytes / 1024).toFixed(2)} KiB`
  }
  return `${bytes} B`
}

function formatInfoText(meta, additionalTitle) {
  const sizeCommas = meta.fileSize.toLocaleString('en-US')
  const lines = [
    `File: ${meta.fileName}`,
    `Size: ${sizeCommas} bytes (${formatHumanBytes(meta.fileSize)}), duration: ${formatDuration(meta.durationSec)}, avg.bitrate: ${meta.avgBitrateKbps} kb/s`,
  ]

  if (meta.audio) {
    const audioParts = [meta.audio.codec_name ?? 'unknown']
    if (meta.audio.sample_rate) {
      audioParts.push(`${meta.audio.sample_rate} Hz`)
    }
    if (meta.audio.channel_layout) {
      audioParts.push(meta.audio.channel_layout)
    } else if (meta.audio.channels) {
      audioParts.push(`${meta.audio.channels} ch`)
    }
    const audioBitrate = Number.parseFloat(meta.audio.bit_rate)
    if (Number.isFinite(audioBitrate) && audioBitrate > 0) {
      audioParts.push(`${Math.round(audioBitrate / 1000)} kb/s`)
    }
    lines.push(`Audio: ${audioParts.join(', ')}`)
  } else {
    lines.push('Audio: none')
  }

  const videoParts = [meta.videoCodec]
  if (meta.pixFmt) {
    videoParts.push(meta.pixFmt)
  }
  videoParts.push(`${meta.rawWidth}x${meta.rawHeight}`)
  if (meta.fps !== null) {
    videoParts.push(`${meta.fps.toFixed(2)} fps(r)`)
  }
  lines.push(`Video: ${videoParts.join(', ')}`)

  if (additionalTitle) {
    lines.push(additionalTitle)
  }

  return lines.join('\n')
}

function escapeImageMagickLabel(text) {
  let escaped = text.replace(/\\/g, '\\\\').replace(/%/g, '%%')
  if (escaped.startsWith('@')) {
    escaped = `\\${escaped}`
  }
  return escaped
}

function computePpmBlankRatio(ppmBuffer) {
  if (!ppmBuffer || ppmBuffer.length < 16 || ppmBuffer[0] !== 0x50 || ppmBuffer[1] !== 0x36) {
    return null
  }

  // Parse P6 binary PPM header: magic, width, height, maxval (skipping # comments)
  let pos = 2
  const tokens = []
  while (tokens.length < 3 && pos < ppmBuffer.length) {
    const byte = ppmBuffer[pos]
    if (byte === 0x23) {
      while (pos < ppmBuffer.length && ppmBuffer[pos] !== 0x0a) {
        pos++
      }
      continue
    }
    if (byte <= 0x20) {
      pos++
      continue
    }
    const start = pos
    while (pos < ppmBuffer.length && ppmBuffer[pos] > 0x20 && ppmBuffer[pos] !== 0x23) {
      pos++
    }
    tokens.push(ppmBuffer.toString('ascii', start, pos))
  }

  if (tokens.length < 3) {
    return null
  }

  // Single whitespace separator after maxval before raw RGB bytes
  pos++
  const width = Number.parseInt(tokens[0], 10)
  const height = Number.parseInt(tokens[1], 10)
  const pixelCount = width * height
  const expectedBytes = pixelCount * 3
  if (!Number.isFinite(pixelCount) || pixelCount <= 0 || pos + expectedBytes > ppmBuffer.length) {
    return null
  }

  const histogram = new Uint32Array(256)
  for (let i = pos, end = pos + expectedBytes; i < end; i += 3) {
    const luma = (77 * ppmBuffer[i] + 150 * ppmBuffer[i + 1] + 29 * ppmBuffer[i + 2]) >> 8
    histogram[luma]++
  }

  let windowSum = 0
  for (let i = 0; i < BLANK_LUMA_WINDOW; i++) {
    windowSum += histogram[i]
  }
  let maxWindowSum = windowSum
  for (let i = BLANK_LUMA_WINDOW; i < 256; i++) {
    windowSum += histogram[i] - histogram[i - BLANK_LUMA_WINDOW]
    if (windowSum > maxWindowSum) {
      maxWindowSum = windowSum
    }
  }

  return maxWindowSum / pixelCount
}

function extractFrameBuffer(inputPath, timestampSec, tileW, tileH, background) {
  return new Promise((resolve, reject) => {
    const vf = [
      "scale='if(gt(sar,0),iw*sar,iw)':ih",
      'setsar=1',
      `scale=${tileW}:${tileH}:force_original_aspect_ratio=decrease:flags=lanczos`,
      `pad=${tileW}:${tileH}:(ow-iw)/2:(oh-ih)/2:color=${background}`,
      'setsar=1',
    ].join(',')

    const args = [
      '-hide_banner',
      '-loglevel', 'error',
      '-ss', timestampSec.toFixed(3),
      '-i', inputPath,
      '-frames:v', '1',
      '-vf', vf,
      '-f', 'image2pipe',
      '-vcodec', 'ppm',
      '-',
    ]

    const child = spawn('ffmpeg', args, { windowsHide: true })
    const stdoutChunks = []
    const stderrChunks = []

    child.stdout.on('data', (chunk) => stdoutChunks.push(chunk))
    child.stderr.on('data', (chunk) => stderrChunks.push(chunk))
    child.on('error', reject)
    child.on('close', (code) => {
      if (code !== 0) {
        resolve({ buffer: null, stderr: Buffer.concat(stderrChunks).toString('utf8').trim() })
        return
      }
      const buffer = Buffer.concat(stdoutChunks)
      resolve({ buffer: buffer.length > 0 ? buffer : null, stderr: '' })
    })
  })
}

async function extractShotWithBlankSkip(inputPath, index, baseTime, step, durationSec, tileW, tileH, config, tmpDir) {
  const maxTime = Math.max(0, durationSec - 0.05)
  const clamp = (t) => Math.max(0, Math.min(t, maxTime))

  const offsets = config.blankSkip <= 1.0
    ? [0, 0.2 * step, -0.2 * step, 0.4 * step, -0.4 * step].slice(0, MAX_BLANK_RETRIES + 1)
    : [0]

  let best = null
  let lastError = ''

  for (const offset of offsets) {
    const candidateTime = clamp(baseTime + offset)
    const { buffer, stderr } = await extractFrameBuffer(inputPath, candidateTime, tileW, tileH, config.background)
    if (!buffer) {
      if (stderr) {
        lastError = stderr
      }
      continue
    }

    const blankRatio = computePpmBlankRatio(buffer) ?? 0
    if (best === null || blankRatio < best.blankRatio) {
      best = { buffer, time: candidateTime, blankRatio }
    }
    if (config.blankSkip > 1.0 || blankRatio < config.blankSkip) {
      break
    }
  }

  // Fallback for truncated or misreported container durations near EOF.
  if (best === null) {
    for (const fallbackTime of [clamp(baseTime * 0.9), 0]) {
      const { buffer, stderr } = await extractFrameBuffer(inputPath, fallbackTime, tileW, tileH, config.background)
      if (buffer) {
        best = { buffer, time: fallbackTime, blankRatio: 0 }
        break
      }
      if (stderr) {
        lastError = stderr
      }
    }
  }

  if (best === null) {
    throw new Error(`ffmpeg could not extract frame ${index + 1} at ${formatDuration(baseTime)}${lastError ? `: ${lastError}` : ''}`)
  }

  const shotPath = path.join(tmpDir, `shot_${String(index).padStart(3, '0')}.ppm`)
  fs.writeFileSync(shotPath, best.buffer)
  return { index, path: shotPath, time: best.time }
}

async function runPool(items, concurrency, worker) {
  const results = new Array(items.length)
  let nextIndex = 0

  async function runWorker() {
    while (nextIndex < items.length) {
      const current = nextIndex++
      results[current] = await worker(items[current], current)
    }
  }

  const workerCount = Math.min(concurrency, items.length)
  await Promise.all(Array.from({ length: workerCount }, () => runWorker()))
  return results
}

function buildTileArgs(shot, config, tsFont) {
  const args = ['(', toImageMagickPath(shot.path)]
  if (config.timestampVisibility === 'shown') {
    const tsPos = TIMESTAMP_GRAVITY[config.timestampLocation]
    const label = formatDuration(shot.time)
    if (tsFont) {
      args.push('-font', tsFont)
    }
    args.push(
      '-pointsize', String(config.timestampSize),
      '-gravity', tsPos.gravity,
      '-fill', config.shadowColor,
      '-annotate', tsPos.shadowOffset, label,
      '-fill', config.timestampColor,
      '-annotate', tsPos.textOffset, label,
    )
  }
  if (config.gap > 0) {
    args.push('-gravity', 'NorthWest', '-splice', `${config.gap}x${config.gap}`)
  }
  args.push(')')
  return args
}

function runImageMagick(magickCmd, args) {
  const res = spawnSync(magickCmd, args, { encoding: 'utf8', windowsHide: true })
  if (res.error || res.status !== 0) {
    throw new Error(`${magickCmd} failed (exit ${res.status}): ${(res.stderr || res.error?.message || '').trim()}`)
  }
}

function composeSheet(shots, meta, tileW, tileH, outputPath, config, toolchain, fonts, tmpDir) {
  const { magickCmd } = toolchain
  const gridHeight = config.rows * tileH + (config.rows + 1) * config.gap

  const buildRowArgs = (rowIndex) => {
    const rowArgs = []
    for (let c = 0; c < config.columns; c++) {
      const shot = shots[rowIndex * config.columns + c]
      rowArgs.push(...buildTileArgs(shot, config, fonts.timestampFont))
    }
    return rowArgs
  }

  // Estimate command length; fall back to per-row staging only for very large grids.
  const estimatedArgChars = shots.length * 160 + 1024
  const args = ['-density', '96', '-background', config.background]

  if (estimatedArgChars > MAX_SINGLE_CMD_CHARS) {
    for (let r = 0; r < config.rows; r++) {
      const rowPath = path.join(tmpDir, `row_${String(r).padStart(3, '0')}.ppm`)
      runImageMagick(magickCmd, [
        '-density', '96',
        '-background', config.background,
        ...buildRowArgs(r),
        '+append',
        toImageMagickPath(rowPath),
      ])
      args.push(toImageMagickPath(rowPath))
    }
  } else {
    for (let r = 0; r < config.rows; r++) {
      args.push('(', ...buildRowArgs(r), '+append', ')')
    }
  }

  args.push('-append')

  if (config.gap > 0) {
    args.push('-gravity', 'SouthEast', '-splice', `${config.gap}x${config.gap}`)
  }

  // Pad grid horizontally to exact requested width on the background color.
  args.push('-gravity', 'Center', '-extent', `${config.width}x${gridHeight}`)

  if (config.infoVisibility === 'shown') {
    const placement = HEADER_PLACEMENT[config.infoLocation]
    const headerText = escapeImageMagickLabel(formatInfoText(meta, config.title))
    const headerArgs = [
      '(',
      '-background', config.background,
      '-fill', config.infoColor,
      '-pointsize', String(config.infoSize),
      '-gravity', placement.align,
    ]
    if (fonts.infoFont) {
      headerArgs.push('-font', fonts.infoFont)
    }
    headerArgs.push(
      `label:${headerText}`,
      '-bordercolor', config.background,
      '-border', '8x6',
      '-gravity', placement.align,
      '-extent', `${config.width}x0`,
      ')',
    )
    args.push(...headerArgs)
    if (placement.edge === 'top') {
      args.push('+swap')
    }
    args.push('-append')
  }

  args.push('-quality', String(config.quality))
  const formatPrefix = config.format === 'jpeg' ? 'jpg' : config.format
  args.push(`${formatPrefix}:${toImageMagickPath(outputPath)}`)

  fs.mkdirSync(path.dirname(path.resolve(outputPath)), { recursive: true })
  runImageMagick(magickCmd, args)
}

async function processVideo(inputPath, outputPath, config, toolchain, fonts) {
  if (config.existingPolicy === 'skip' && fs.existsSync(outputPath)) {
    console.log(`skip (exists): ${outputPath}`)
    return
  }

  const meta = probeVideo(inputPath)
  const tileW = Math.floor((config.width - (config.columns + 1) * config.gap) / config.columns)
  if (tileW < 16) {
    throw new Error(`width ${config.width} is too narrow for ${config.columns} columns with gap ${config.gap}`)
  }
  const tileH = Math.max(2, Math.round((tileW * meta.displayHeight) / meta.displayWidth))

  const totalShots = config.columns * config.rows
  const step = meta.durationSec / (totalShots + 1)
  const indices = Array.from({ length: totalShots }, (_, i) => i)

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'thumbme-'))
  try {
    const shots = await runPool(indices, config.concurrency, (idx) => {
      const baseTime = step * (idx + 1)
      return extractShotWithBlankSkip(inputPath, idx, baseTime, step, meta.durationSec, tileW, tileH, config, tmpDir)
    })
    composeSheet(shots, meta, tileW, tileH, outputPath, config, toolchain, fonts, tmpDir)
    console.log(`created: ${outputPath}`)
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true })
  }
}

async function main() {
  const config = parseCli(process.argv.slice(2))
  const toolchain = detectToolchain()
  const inputFiles = collectInputFiles(config.inputs, config.directoryRecursion)

  const fonts = {
    infoFont: resolveFont(config.infoFont, toolchain.magickCmd),
    timestampFont: resolveFont(config.timestampFont, toolchain.magickCmd),
  }

  let failures = 0
  for (const inputPath of inputFiles) {
    const outputPath = resolveOutputPath(inputPath, config, inputFiles.length)
    try {
      await processVideo(inputPath, outputPath, config, toolchain, fonts)
    } catch (err) {
      failures++
      console.error(`thumbme: failed on ${inputPath}: ${err.message}`)
    }
  }

  if (failures > 0) {
    process.exit(1)
  }
}

main()

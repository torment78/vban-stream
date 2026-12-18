# VBAN-Frame video reception

Version 0.3.0 adds two video inputs configured in Tools → VBAN Stream Settings →
Video inputs and the separate `VBAN Video` OBS source (`vban_video_input`). Audio
source IDs and the existing settings path remain unchanged. Older settings load
with both video slots disabled. Settings continue to use version 1 with an optional
`videos` array.

## Protocol and threading

The receiver follows [VB-Audio's VBAN specification revision 13](https://vb-audio.com/Voicemeeter/VBANProtocol_Specifications.pdf),
pages 23–25. It accepts protocol 0x80, default subtype, a 16-byte ASCII stream name,
a little-endian 16-bit packet index and a 32-bit image counter. A datagram is at most
1464 bytes, including the 28-byte header. Start, continuation and end fragments
are reassembled; single-packet start+end and continuation+end are supported.

Matching requires an enabled slot, sender IPv4 and exact stream name. VBAN audio
and frame packets are demultiplexed before parsing, even when they share a name.
One UDP socket serves all inputs. The receive thread queues video packets and the
separate video worker reassembles and decodes them with Qt's JPEG/PNG readers, or
FFmpeg's h264 decoder for H.264. Audio playback and return mixing do not decode images.

Only complete, valid images are published. A missing/out-of-order fragment discards
the current image; the next valid start recovers. Duplicate/older fragments cannot
replace newer pictures. Counters wrap naturally; a sender restart can recover after
two quiet seconds. No retransmission or video frame-rate conversion is attempted.

Limits: 4096 queued datagrams (about 6 MiB), 48 MiB per compressed image, two seconds
for partial assembly, maximum dimension 4096 and maximum pixel count 4096 × 2160.
Image type and dimensions are checked before decoding. Stale queued packets and
old configuration generations are ignored. Slow decoding or overload can drop
frames; these limits are not a guarantee of two simultaneous 4K/30 streams.

## H.264 (VM Remote 0.8.56 and later)

In VM Remote 0.8.56 or later, open **Settings → SHARE → CAMERA → CAM VBAN →
Picture format** and select **H.264**. JPEG is the default. In VBAN Stream 0.3.7,
open **Tools → VBAN Stream Settings → Video inputs**. Each slot has its own
**Accept H.264** checkbox. Click **Apply** to change it without restarting OBS.
The optional boolean `accept_h264` in each `videos` entry defaults to true,
including for settings saved by earlier versions. With it off, the receiver skips
H.264 decoding and reports **H.264 arriving: turned off here** when those packets
arrive. JPEG and PNG remain available.

The H.264 payload is an ElkaSoft extension. The VBAN-Frame header, fragments
and picture counter remain unchanged. Each picture carries one H.264 access
unit in Annex B format. The worker tells JPEG (`FF D8 FF`), PNG (`89 50 4E 47 ...`) and H.264 (start code `00 00 00 01`
or `00 00 01`) apart by their first bytes, so a stream may switch between them at any picture.

- Each complete unit is fed whole to FFmpeg's h264 decoder (low delay, one thread; the
  stream has no B-frames) and the 8-bit 4:2:0 picture is converted to RGBA with the
  stream's matrix and range (BT.601/709/2020; unspecified HD is treated as BT.709),
  the same RGBA path as JPEG/PNG.
- The decoder waits for a key frame (a unit with an IDR) at the start, after a gap in
  the picture counter, after a dropped incomplete picture, after a decode error and
  after a switch from JPEG/PNG. Meanwhile the last good picture stays (the usual
  three-second timeout still applies). Skipped units are counted in the hover text
  ("H.264 pictures skipped until a key frame"); decoder errors count as decode errors.
- A new SPS (the phone turned between wide and tall) sets up a fresh decoder, so the
  picture size changes at that key frame.
- FFmpeg comes from OBS itself. The plugin does not link it: at run time it uses the
  libavcodec/libavutil pair OBS has loaded (FFmpeg 8: avcodec-62, OBS 32; FFmpeg 7:
  avcodec-61, OBS 31; FFmpeg 6: avcodec-60), found by name on Windows and among the
  loaded images on macOS. Only stable FFmpeg API calls and the leading AVPacket/AVFrame
  fields are used. The 4096 × 2160 pixel limit is also given to FFmpeg (`max_pixels`).
- The OBS → VBAN-Frame sender is unchanged (JPEG/PNG).

OBS pulls the latest decoded RGBA image on its video tick. Sources sharing a slot
share reception/decoding. A source is initially opaque black at 1280 × 720, uses
native incoming dimensions once available, and returns to black at its last size
after three seconds without a complete image. Received PNG alpha is preserved.

The dialog is dark, scoped to the plugin window. It does not change OBS's global
theme. Version 0.3.1 adds optional [mouse return](MOUSE-RETURN.md) through the
Studio Mode Program view. The source still does not advertise a separate OBS
Interact window, and keyboard typing is not forwarded.

## Verification

- `video-tests`: official wire framing, loss, duplicates, delayed old starts,
  counter wrap, timeouts and bounded assembly; two real loopback UDP streams with
  PNG/JPEG pixel checks, codec switching, invalid images, route edits, sender/name
  filters, same-name audio isolation, video-only mode and shutdown. H.264: 11 access
  units from a synthetic test pattern (`tests/data/rotation-pattern.h264`, embedded with
  Qt's resource compiler) sent over loopback UDP: starting mid-stream, key frame and
  deltas, a lost picture and an incomplete picture with recovery at the next key frame,
  1280 × 720 → 720 × 1280 → 1280 × 720, JPEG/H.264/PNG switching, per-input opt-out
  and recovery after a broken key frame.
- To replay both full recordings locally, run
  `video-tests.exe wide-1280x720.h264 wide-tall-wide-with-loss.h264` with paths to
  the original files. Both streams run together over loopback UDP. The test checks
  all 249 wide pictures, the two rotations in the 503-picture recording, the last
  good image during corruption, recovery on a key frame and queue drops. The
  recordings are separate from the installer.
- `obs-smoke`: built plugin registration, source flags and picker, old settings and per-input choices,
  and screenshots of the new video tab alongside existing audio checks.
- `obs-video-smoke32` (Windows): the distributed DLL with official OBS 32.2.1,
  D3D11 rendering and captured output pixels; both streams, source switching,
  timeout-to-black and recovery. The host requests native BGRA output.
- Existing audio protocol, monitor returns and 1–8 channel tests remain required.
- Mac CI runs the protocol/UDP and module tests on Apple Silicon and Intel.

A real VoiceMeeter/Matrix sender over the user's LAN still needs testing. These
synthetic senders use the documented protocol; they cannot establish every sender
version's behaviour, LAN packet delivery or sustained production performance.

## 0.3.0 results (6 October 2026)

Source commit: `678e76b969e40253477ae456978fe76afc57f57a`.
Windows: 13/13 CTest checks, OBS 32.2.1 return/video/1–8-channel tests, and
53/53 installer checks passed. The installer and both manual packages contain
the same tested DLL (SHA256 `28de5e1a7f727980576f04331449784f2eb8528869dbda7a5b8ae0e95a58617a`).

[Mac build and Intel validation](https://github.com/torment78/vban-stream/actions/runs/37513302602)
passed: 13/13 tests on Apple Silicon, followed by the same packaged plugin's
protocol, video UDP, UI/module, monitor-return and multichannel tests on Intel.
The D3D11 rendering test is Windows-only; Mac OBS GUI/video display remains a user test.

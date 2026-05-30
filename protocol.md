# Android Mirror — Wire Protocol

## Transport

TCP over a local Wi-Fi network. Default port: **27183**.

The Android app acts as the **server** (TCP listener + mDNS advertiser).  
The macOS app acts as the **client** (mDNS browser + TCP connector).

## mDNS Service

- Service type: `_androidmirror._tcp`
- Service name: `AndroidMirror` (may be suffixed with a number if duplicates exist)

## Packet Framing

Every packet in both directions uses this 5-byte header:

```
+----------+-------------------+-----------------+
| 1 byte   |  4 bytes (BE)     |  N bytes        |
| type     |  payload length   |  payload        |
+----------+-------------------+-----------------+
```

All multi-byte integers are **big-endian**.

## Packet Types

### `0x01` — Codec Config (Android → Mac)

Sent **once** immediately after the client connects, before any video frames.

**Payload:** SPS and PPS NAL units concatenated, each prefixed with a 4-byte Annex-B
start code (`0x00 0x00 0x00 0x01`).

The macOS client must parse this to create a `CMVideoFormatDescription` before
attempting to decode any `0x02` frames.

### `0x02` — Video Frame (Android → Mac)

One H.264 NAL unit per packet (Annex-B start codes, `video/avc` Baseline profile).

**Payload:** Raw H.264 byte stream beginning with a start code.

IDR (keyframe) packets are sent every 2 seconds to allow the client to
recover from missed frames.

### `0x03` — Input Event (Mac → Android)

UTF-8 JSON body. The Android AccessibilityService decodes and dispatches the gesture.

**Tap:**
```json
{ "type": "tap", "x": 0.42, "y": 0.73 }
```

**Swipe:**
```json
{ "type": "swipe", "x1": 0.5, "y1": 0.8, "x2": 0.5, "y2": 0.2, "duration": 300 }
```

**Key (Android global action keycode):**
```json
{ "type": "key", "keycode": 4 }
```

Coordinates `x` / `y` are **normalized** (0.0 = left/top, 1.0 = right/bottom) relative to
the device's physical screen resolution, NOT the stream resolution.

`duration` for swipe is in **milliseconds** (default 300 ms).

## Session Lifecycle

```
Mac (client)                        Android (server)
─────────────────────────────────────────────────────
                  [mDNS browse]
                  [discover service]
TCP connect()  ──────────────────►
                  ◄──────────────  0x01 codec config
                  ◄──────────────  0x02 video frame
                  ◄──────────────  0x02 video frame  (30 fps)
                  ...
0x03 tap       ──────────────────►
                  ◄──────────────  0x02 video frame (updated content)
TCP close()    ──────────────────►
                  [server waits for next client]
```

## Codec Details

| Parameter        | Value                              |
|------------------|------------------------------------|
| Video codec      | H.264 / AVC                        |
| Profile          | Baseline, Level 3.1                |
| Bitrate          | 4 Mbps CBR                         |
| Frame rate       | 30 fps                             |
| Resolution       | Native / 2 (e.g. 720 × 1440)      |
| Key frame interval | 2 seconds                        |
| Pixel format     | YUV 420 (encoder internal)         |
| Decode output    | BGRA 32-bit (VideoToolbox)         |

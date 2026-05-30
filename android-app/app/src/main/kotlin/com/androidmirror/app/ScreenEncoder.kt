package com.androidmirror.app

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Bundle
import android.util.Log
import android.view.Surface
import java.io.OutputStream

/**
 * Encodes the VirtualDisplay surface to H.264 and writes frames to the provided OutputStream.
 * Call start() after setting outputStream, stop() to release.
 */
class ScreenEncoder(
    private val width: Int,
    private val height: Int,
    private val bitrateBps: Int = 2_500_000,   // 2.5 Mbps — lower latency over WiFi
    private val frameRate: Int = 30,
    private val iFrameIntervalSec: Int = 1,    // keyframe every 1s for fast screen-change recovery
) {
    private val tag = "ScreenEncoder"

    private lateinit var codec: MediaCodec
    private var running = false

    /** The Surface to feed into MediaProjection.createVirtualDisplay() */
    lateinit var inputSurface: Surface
        private set

    /** Set before calling start(). Receives SPS/PPS and frame packets. */
    @Volatile var outputStream: OutputStream? = null

    /** Cached SPS+PPS bytes so late-connecting clients can receive codec config. */
    @Volatile var cachedCodecConfig: ByteArray? = null

    fun prepare() {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, bitrateBps)
            setInteger(MediaFormat.KEY_FRAME_RATE, frameRate)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, iFrameIntervalSec)
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
            // Baseline profile for broadest decoder compatibility
            setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
            setInteger(MediaFormat.KEY_LEVEL, MediaCodecInfo.CodecProfileLevel.AVCLevel31)
        }

        codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        inputSurface = codec.createInputSurface()
    }

    fun start() {
        running = true
        codec.start()
        drainLoop()
    }

    /**
     * Ask the encoder for an IDR keyframe on the next output buffer.
     * Call this whenever a new client connects so the decoder always gets
     * a complete reference frame as its first input.
     */
    fun requestKeyFrame() {
        if (!running) return
        try {
            val params = Bundle()
            params.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            codec.setParameters(params)
        } catch (_: Exception) {}
    }

    fun stop() {
        running = false
        codec.signalEndOfInputStream()
        codec.stop()
        codec.release()
        inputSurface.release()
    }

    private fun drainLoop() {
        val info = MediaCodec.BufferInfo()
        var codecConfigSent = false

        while (running) {
            val index = try {
                codec.dequeueOutputBuffer(info, 10_000L)
            } catch (e: IllegalStateException) {
                Log.i(tag, "Encoder stopped: ${e.message}")
                break
            }
            if (index < 0) continue

            val outBuf = codec.getOutputBuffer(index) ?: continue

            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                // SPS + PPS — cache so late-connecting clients get it on connect.
                val configBytes = ByteArray(info.size)
                outBuf.position(info.offset)
                outBuf.get(configBytes)
                cachedCodecConfig = configBytes          // always save
                outputStream?.let { Protocol.write(it, Protocol.TYPE_CODEC_CONFIG, configBytes) }
                codecConfigSent = true
                codec.releaseOutputBuffer(index, false)
                continue
            }

            if (!codecConfigSent) {
                codec.releaseOutputBuffer(index, false)
                continue
            }

            if (info.size > 0) {
                val frame = ByteArray(info.size)
                outBuf.position(info.offset)
                outBuf.get(frame)
                try {
                    outputStream?.let { Protocol.write(it, Protocol.TYPE_VIDEO_FRAME, frame) }
                } catch (e: Exception) {
                    Log.w(tag, "Client disconnected: ${e.message}")
                    running = false
                }
            }

            codec.releaseOutputBuffer(index, false)

            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
        }
    }
}

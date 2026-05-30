package com.androidmirror.app

import java.io.OutputStream
import java.nio.ByteBuffer

/**
 * Wire protocol between Android and macOS over TCP.
 *
 * Every packet:
 *   [1 byte type][4 bytes big-endian payload length][payload bytes]
 */
object Protocol {
    const val PORT = 27183
    const val SERVICE_TYPE = "_androidmirror._tcp"
    const val SERVICE_NAME = "AndroidMirror"

    const val TYPE_CODEC_CONFIG: Byte = 0x01  // SPS + PPS concatenated
    const val TYPE_VIDEO_FRAME: Byte  = 0x02  // raw H.264 NAL unit
    const val TYPE_INPUT_EVENT: Byte  = 0x03  // JSON touch/key event from Mac

    fun write(out: OutputStream, type: Byte, payload: ByteArray) {
        val header = ByteBuffer.allocate(5)
        header.put(type)
        header.putInt(payload.size)
        out.write(header.array())
        out.write(payload)
        out.flush()
    }
}

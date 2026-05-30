package com.androidmirror.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.io.IOException
import java.net.ServerSocket
import java.net.Socket

/**
 * Accepts a single TCP client and bridges it to the ScreenEncoder.
 * Also registers an mDNS/NSD service so the Mac can discover this device.
 */
class StreamServer(
    private val context: Context,
    private val encoder: ScreenEncoder,
) {
    private val tag = "StreamServer"
    private val scope = CoroutineScope(Dispatchers.IO)

    private var serverSocket: ServerSocket? = null
    private var nsdManager: NsdManager? = null
    private var registrationListener: NsdManager.RegistrationListener? = null

    /** Called when a client connects. The socket is the active connection. */
    var onClientConnected: ((Socket) -> Unit)? = null
    var onClientDisconnected: (() -> Unit)? = null
    /** Called for every TYPE_INPUT_EVENT packet received from the Mac. */
    var onInputEvent: ((String) -> Unit)? = null

    fun start() {
        scope.launch {
            try {
                val server = ServerSocket(Protocol.PORT)
                serverSocket = server
                registerNsd(server.localPort)
                Log.i(tag, "Listening on port ${server.localPort}")

                while (true) {
                    val client = server.accept()
                    Log.i(tag, "Client connected from ${client.inetAddress}")
                    handleClient(client)
                }
            } catch (e: Exception) {
                Log.w(tag, "Server stopped: ${e.message}")
            }
        }
    }

    fun stop() {
        unregisterNsd()
        serverSocket?.close()
        serverSocket = null
    }

    private fun handleClient(client: Socket) {
        val out = client.getOutputStream()
        // Send cached SPS+PPS BEFORE enabling frame output so the decoder
        // is always configured before the first video frame arrives.
        encoder.cachedCodecConfig?.let { Protocol.write(out, Protocol.TYPE_CODEC_CONFIG, it) }
        encoder.outputStream = out
        encoder.requestKeyFrame()   // ensure first frame after connect is always IDR
        onClientConnected?.invoke(client)

        // Read loop: receive TYPE_INPUT_EVENT packets from Mac
        scope.launch {
            val ins = client.getInputStream()
            val clientAddr = client.inetAddress.hostAddress
            Log.i(tag, "Read loop started for $clientAddr")
            try {
                val headerBuf = ByteArray(5)
                while (true) {
                    // Read exactly 5 header bytes; throw on EOF.
                    var hRead = 0
                    while (hRead < 5) {
                        val n = ins.read(headerBuf, hRead, 5 - hRead)
                        if (n == -1) throw IOException("EOF reading header from $clientAddr")
                        hRead += n
                    }
                    val typeRaw = headerBuf[0].toInt() and 0xFF
                    val length = ((headerBuf[1].toInt() and 0xFF) shl 24) or
                            ((headerBuf[2].toInt() and 0xFF) shl 16) or
                            ((headerBuf[3].toInt() and 0xFF) shl 8) or
                            (headerBuf[4].toInt() and 0xFF)
                    val hexHeader = headerBuf.joinToString("") { "%02X".format(it) }
                    Log.i(tag, "[$clientAddr] header hex=$hexHeader type=0x${typeRaw.toString(16)} len=$length")

                    if (length < 0 || length > 65536) {
                        Log.e(tag, "[$clientAddr] invalid length $length, dropping connection")
                        break
                    }

                    val payload = ByteArray(length)
                    var pRead = 0
                    while (pRead < length) {
                        val n = ins.read(payload, pRead, length - pRead)
                        if (n == -1) throw IOException("EOF reading payload from $clientAddr")
                        pRead += n
                    }

                    when (typeRaw) {
                        Protocol.TYPE_INPUT_EVENT.toInt() and 0xFF -> {
                            val json = String(payload, Charsets.UTF_8)
                            Log.i(tag, "[$clientAddr] input event: $json")
                            onInputEvent?.invoke(json)
                        }
                        else -> Log.w(tag, "[$clientAddr] unknown type 0x${typeRaw.toString(16)}, ignoring")
                    }
                }
            } catch (e: Exception) {
                Log.i(tag, "[$clientAddr] read loop ended: ${e.message}")
            } finally {
                client.close()
                encoder.outputStream = null
                onClientDisconnected?.invoke()
            }
        }
    }

    private fun registerNsd(port: Int) {
        val serviceInfo = NsdServiceInfo().apply {
            serviceName = Protocol.SERVICE_NAME
            serviceType = Protocol.SERVICE_TYPE
            setPort(port)
        }

        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) { Log.i(tag, "NSD registered: ${info.serviceName}") }
            override fun onRegistrationFailed(info: NsdServiceInfo, code: Int) { Log.e(tag, "NSD registration failed: $code") }
            override fun onServiceUnregistered(info: NsdServiceInfo) { Log.i(tag, "NSD unregistered") }
            override fun onUnregistrationFailed(info: NsdServiceInfo, code: Int) { Log.e(tag, "NSD unregistration failed: $code") }
        }

        nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
        nsdManager?.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, listener)
        registrationListener = listener
    }

    private fun unregisterNsd() {
        registrationListener?.let { nsdManager?.unregisterService(it) }
        registrationListener = null
    }
}

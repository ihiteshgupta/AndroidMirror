package com.androidmirror.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import android.view.WindowManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class MirrorService : Service() {
    private val tag = "MirrorService"
    private val scope = CoroutineScope(Dispatchers.IO)

    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var encoder: ScreenEncoder? = null
    private var server: StreamServer? = null

    companion object {
        const val ACTION_START = "com.androidmirror.START"
        private const val CHANNEL_ID = "mirror_channel"
        private const val NOTIFICATION_ID = 1
    }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != ACTION_START) return START_NOT_STICKY

        val resultCode = MainActivity.pendingResultCode
        val data      = MainActivity.pendingData
        if (resultCode == 0 || data == null) {
            Log.e(tag, "No pending projection consent")
            stopSelf()
            return START_NOT_STICKY
        }
        MainActivity.pendingResultCode = 0
        MainActivity.pendingData = null

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                buildNotificationWith("Starting…"),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
            )
        } else {
            startForeground(NOTIFICATION_ID, buildNotificationWith("Starting…"))
        }

        val projMgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = projMgr.getMediaProjection(resultCode, data)
        mediaProjection = projection

        projection.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                Log.i(tag, "MediaProjection stopped")
                stopSelf()
            }
        }, Handler(Looper.getMainLooper()))

        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val (screenW, screenH) = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            bounds.width() to bounds.height()
        } else {
            @Suppress("DEPRECATION")
            val dm = android.util.DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            dm.widthPixels to dm.heightPixels
        }

        val streamWidth  = (screenW / 2) and 0.inv().xor(1)
        val streamHeight = (screenH / 2) and 0.inv().xor(1)

        val enc = ScreenEncoder(streamWidth, streamHeight)
        encoder = enc
        enc.prepare()

        val srv = StreamServer(this, enc)
        server = srv
        srv.onClientConnected = { socket ->
            val ip = socket.inetAddress.hostAddress ?: "unknown"
            Log.i(tag, "Mac connected from $ip")
            Handler(Looper.getMainLooper()).post {
                MainActivity.instance?.connectedClient = ip
            }
            updateNotification("Connected to Mac ($ip)")
        }
        srv.onClientDisconnected = {
            Log.i(tag, "Mac disconnected")
            Handler(Looper.getMainLooper()).post {
                MainActivity.instance?.connectedClient = null
            }
            updateNotification("Streaming screen to Mac…")
        }
        srv.onInputEvent = { json -> InputReceiver.instance?.onInputEvent(json) }
        srv.start()

        virtualDisplay = projection.createVirtualDisplay(
            "AndroidMirror",
            streamWidth,
            streamHeight,
            resources.displayMetrics.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            enc.inputSurface,
            null,
            null,
        )

        scope.launch { enc.start() }

        updateNotification("Streaming screen to Mac…")
        Log.i(tag, "Streaming started at ${streamWidth}x${streamHeight}")
        return START_STICKY
    }

    override fun onDestroy() {
        encoder?.stop()
        virtualDisplay?.release()
        mediaProjection?.stop()
        server?.stop()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun buildNotificationWith(text: String): Notification =
        Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Android Mirror")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_menu_share)
            .build()

    private fun updateNotification(text: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotificationWith(text))
    }

    private fun createNotificationChannel() {
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Screen Mirroring",
            NotificationManager.IMPORTANCE_LOW,
        )
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
            .createNotificationChannel(channel)
    }
}

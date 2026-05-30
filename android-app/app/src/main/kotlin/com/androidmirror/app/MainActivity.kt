package com.androidmirror.app

import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.net.wifi.WifiManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

class MainActivity : ComponentActivity() {

    private var streaming by mutableStateOf(false)
    private var ipAddress by mutableStateOf("")
    var connectedClient by mutableStateOf<String?>(null)

    private val projectionRequest = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        if (result.resultCode == RESULT_OK && result.data != null) {
            pendingResultCode = result.resultCode
            pendingData = result.data
            startForegroundService(Intent(this, MirrorService::class.java).apply {
                action = MirrorService.ACTION_START
            })
            streaming = true
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        instance = this
        ipAddress = getLocalIpAddress()
        setContent { MirrorUi() }
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    @Composable
    fun MirrorUi() {
        MaterialTheme {
            Surface(modifier = Modifier.fillMaxSize()) {
                Column(
                    modifier = Modifier.fillMaxSize().padding(32.dp),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text("Android Mirror", style = MaterialTheme.typography.headlineMedium)
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = if (ipAddress.isNotEmpty()) "Device IP: $ipAddress" else "No WiFi",
                        style = MaterialTheme.typography.bodyMedium,
                    )
                    Spacer(Modifier.height(32.dp))

                    if (!streaming) {
                        Text(
                            "Before streaming, enable\n\"Android Mirror Input\" in\nSettings → Accessibility.",
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.padding(bottom = 16.dp),
                        )
                        Button(onClick = { requestProjectionPermission() }) {
                            Text("Start Mirroring")
                        }
                    } else {
                        val client = connectedClient
                        if (client != null) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier.padding(bottom = 8.dp),
                            ) {
                                Surface(
                                    color = MaterialTheme.colorScheme.primaryContainer,
                                    shape = MaterialTheme.shapes.small,
                                ) {
                                    Text(
                                        "● Connected",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                                    )
                                }
                            }
                            Text(
                                "Mac at $client",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(bottom = 16.dp),
                            )
                        } else {
                            Text(
                                "Streaming — open Android Mirror on your Mac.",
                                style = MaterialTheme.typography.bodyMedium,
                                modifier = Modifier.padding(bottom = 16.dp),
                            )
                        }
                        OutlinedButton(onClick = { stopStreaming() }) {
                            Text("Stop")
                        }
                    }
                }
            }
        }
    }

    private fun requestProjectionPermission() {
        val mgr = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        projectionRequest.launch(mgr.createScreenCaptureIntent())
    }

    private fun stopStreaming() {
        stopService(Intent(this, MirrorService::class.java))
        pendingResultCode = 0
        pendingData = null
        streaming = false
    }

    private fun getLocalIpAddress(): String {
        @Suppress("DEPRECATION")
        val ip = (applicationContext.getSystemService(WIFI_SERVICE) as WifiManager).connectionInfo.ipAddress
        return if (ip == 0) "" else
            "${ip and 0xFF}.${(ip shr 8) and 0xFF}.${(ip shr 16) and 0xFF}.${(ip shr 24) and 0xFF}"
    }

    companion object {
        @Volatile var instance: MainActivity? = null
        @Volatile var pendingResultCode: Int = 0
        @Volatile var pendingData: Intent? = null
    }
}

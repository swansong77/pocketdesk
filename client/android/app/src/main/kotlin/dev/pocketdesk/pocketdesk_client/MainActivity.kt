package dev.pocketdesk.pocketdesk_client

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.NetworkInterface

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val NETWORK_CHANNEL = "dev.pocketdesk/network"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NETWORK_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getTailscaleStatus" -> result.success(detectAndroidTailscaleStatus())
                    else -> result.notImplemented()
                }
            }
    }

    private fun isTailscaleIpv4(ip: String): Boolean {
        val parts = ip.split(".")
        if (parts.size != 4) return false
        val first = parts[0].toIntOrNull() ?: return false
        val second = parts[1].toIntOrNull() ?: return false
        return first == 100 && second in 64..127
    }

    private fun detectAndroidTailscaleStatus(): Map<String, Any?> {
        var vpnActive = false
        var tailscaleIp: String? = null
        var tailscaleIpv6: String? = null
        var ifaceName: String? = null

        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null) {
                @Suppress("DEPRECATION")
                for (network in cm.allNetworks) {
                    val caps = cm.getNetworkCapabilities(network) ?: continue
                    if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                        vpnActive = true
                        val lp = cm.getLinkProperties(network)
                        if (lp != null) {
                            if (ifaceName == null && lp.interfaceName != null) {
                                ifaceName = lp.interfaceName
                            }
                            for (la in lp.linkAddresses) {
                                val host = la.address?.hostAddress?.split("%")?.firstOrNull() ?: continue
                                if (la.address is Inet4Address && isTailscaleIpv4(host)) {
                                    tailscaleIp = tailscaleIp ?: host
                                } else if (host.lowercase().startsWith("fd7a:115c:a1e0:")) {
                                    tailscaleIpv6 = tailscaleIpv6 ?: host
                                }
                            }
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }

        if (tailscaleIp == null || tailscaleIpv6 == null) {
            try {
                val ifaces = NetworkInterface.getNetworkInterfaces()
                while (ifaces != null && ifaces.hasMoreElements()) {
                    val ni = ifaces.nextElement()
                    if (!ni.isUp || ni.isLoopback) continue
                    val addrs = ni.inetAddresses
                    while (addrs.hasMoreElements()) {
                        val addr = addrs.nextElement()
                        val host = addr.hostAddress?.split("%")?.firstOrNull() ?: continue
                        if (addr is Inet4Address && isTailscaleIpv4(host)) {
                            tailscaleIp = tailscaleIp ?: host
                            ifaceName = ifaceName ?: ni.name
                        } else if (host.lowercase().startsWith("fd7a:115c:a1e0:")) {
                            tailscaleIpv6 = tailscaleIpv6 ?: host
                            ifaceName = ifaceName ?: ni.name
                        }
                    }
                }
            } catch (_: Throwable) {
            }
        }

        return mapOf(
            "vpnActive" to vpnActive,
            "tailscaleIp" to tailscaleIp,
            "tailscaleIpv6" to tailscaleIpv6,
            "interfaceName" to ifaceName,
        )
    }
}

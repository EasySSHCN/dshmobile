package com.dshmobile.app.net

import com.dshmobile.core.relay.LanTransportLogic
import java.net.Inet4Address
import java.net.NetworkInterface

/** 本机地址来源（生产 = [NetworkInterfaceLocalAddrProvider]；测试注入固定列表）。 */
fun interface LanLocalAddrProvider {
    fun addresses(): List<String>

    fun selected(): String = LanTransportLogic.pickLanLocalAddr(addresses())
}

/**
 * `NetworkInterface` 枚举本机 IPv4/IPv6（无需新增权限）：
 *  - 仅启用且非回环网卡；排除回环/链路本地由 [LanTransportLogic.pickLanLocalAddr] 统一完成；
 *  - IPv6 去 zone id（scope）；IPv4 列表靠前不影响最后的 IPv4 优先规则；
 *  - 任何异常只返回空列表（视为不同网段 → 走 relay，零回归）。
 */
class NetworkInterfaceLocalAddrProvider : LanLocalAddrProvider {
    override fun addresses(): List<String> {
        val out = ArrayList<String>()
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return out
            for (nif in interfaces) {
                try {
                    if (!nif.isUp || nif.isLoopback) continue
                    for (addr in nif.inetAddresses) {
                        val host = addr.hostAddress ?: continue
                        out.add(host.substringBefore('%'))
                    }
                } catch (_: Exception) {
                    // 单网卡读取失败忽略，继续其它网卡
                }
            }
        } catch (_: Exception) {
            return emptyList()
        }
        return out
    }

    /** 仅 IPv4 的简化视图（调试/测试用；正常路径用 [selected]）。 */
    fun ipv4Addresses(): List<String> = addresses().filter { addr ->
        try {
            java.net.InetAddress.getByName(addr) is Inet4Address
        } catch (_: Exception) {
            false
        }
    }
}

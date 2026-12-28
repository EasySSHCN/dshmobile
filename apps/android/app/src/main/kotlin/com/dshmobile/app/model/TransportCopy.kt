package com.dshmobile.app.model

/**
 * LAN 直连 / 跨网直连 / 中继 — Android 四语言最小文案层（2026-12-25，M1）。
 *
 * 口径（见 `docs/Android直连缺口-P0方案与排期-20261225.md` D.2）：
 *  - 本轮新增用户可见文案（3 个传输标签、2 个开关标题/说明、设置页“当前连接方式”）覆盖四语言；
 *  - 取值与 Harmony `UiTexts.ets` 的 zh-Hans / zh-TW / en / ko 逐字一致（transportDirect* / stLanDirect* / stSrflx*）；
 *  - Android 暂无整端 UI 语言设置，按系统 locale 解析，复用 [SessionOrderCopy.resolveLang] 同口径；
 *  - 不宣称 Android 整端四语言已完成。纯 Kotlin，可 JVM 单测。
 */
data class TransportStrings(
    val transportDirectLan: String,
    val transportDirectRemote: String,
    val transportRelay: String,
    val stLanDirect: String,
    val stLanDirectDesc: String,
    val stSrflx: String,
    val stSrflxDesc: String,
    /** 设置页“当前连接方式”小标题（Android 设置页新增行）。 */
    val connectionMethodTitle: String,
) {
    /** kind: lan / remote / relay（其它值按 relay 显示，如实不虚报直连）。 */
    fun transportLabel(kind: String): String = when (kind) {
        "lan" -> transportDirectLan
        "remote" -> transportDirectRemote
        else -> transportRelay
    }
}

object TransportCopy {
    const val LANG_ZH_HANS = "zh-Hans"
    const val LANG_ZH_TW = "zh-TW"
    const val LANG_EN = "en"
    const val LANG_KO = "ko"

    val zhHans: TransportStrings = TransportStrings(
        transportDirectLan = "局域网直连",
        transportDirectRemote = "跨网直连",
        transportRelay = "中继连接",
        stLanDirect = "局域网直连",
        stLanDirectDesc = "与电脑端同处一个局域网时，自动优先走局域网直连传输（更省流量、延迟更低）；探测失败自动回退中继，不影响使用。未配对时不生效。",
        stSrflx = "跨网直连",
        stSrflxDesc = "电脑不在同一局域网时，通过 STUN 探测自动尝试跨网打洞直连（更省流量、延迟更低）；探测失败自动回退中继，不影响使用。需同时开启“局域网直连”；未配对时不生效。",
        connectionMethodTitle = "当前连接方式",
    )

    val zhTw: TransportStrings = TransportStrings(
        transportDirectLan = "區域網路直連",
        transportDirectRemote = "跨網直連",
        transportRelay = "中繼連線",
        stLanDirect = "區域網路直連",
        stLanDirectDesc = "與電腦端同處一個區域網路時，自動優先走區域網路直連傳輸（更省流量、延遲更低）；探測失敗自動回退中繼，不影響使用。未配對時不生效。",
        stSrflx = "跨網直連",
        stSrflxDesc = "電腦不在同一區域網路時，透過 STUN 探測自動嘗試跨網打洞直連（更省流量、延遲更低）；探測失敗自動回退中繼，不影響使用。需同時開啟「區域網路直連」；未配對時不生效。",
        connectionMethodTitle = "目前連線方式",
    )

    val en: TransportStrings = TransportStrings(
        transportDirectLan = "LAN direct",
        transportDirectRemote = "Cross-network direct",
        transportRelay = "Relay connection",
        stLanDirect = "LAN direct",
        stLanDirectDesc = "When on the same LAN as the PC, prefer direct LAN transfer (less data, lower latency); falls back to the relay automatically if probing fails. Inactive until paired.",
        stSrflx = "Cross-network direct",
        stSrflxDesc = "When the PC is not on the same LAN, STUN probing tries a direct cross-network connection (less data, lower latency); falls back to the relay automatically. Requires “LAN direct” to be on; inactive until paired.",
        connectionMethodTitle = "Current connection",
    )

    val ko: TransportStrings = TransportStrings(
        transportDirectLan = "LAN 직접 연결",
        transportDirectRemote = "교차 네트워크 직접 연결",
        transportRelay = "릴레이 연결",
        stLanDirect = "LAN 직접 연결",
        stLanDirectDesc = "PC와 같은 LAN에 있으면 LAN 직접 전송을 우선 사용합니다(데이터 절약, 지연 감소). 감지 실패 시 자동으로 릴레이로 전환되며 사용에는 영향이 없습니다. 페어링 전에는 적용되지 않습니다.",
        stSrflx = "교차 네트워크 직접 연결",
        stSrflxDesc = "PC가 같은 LAN에 없으면 STUN 감지로 교차 네트워크 직접 연결을 시도합니다(데이터 절약, 지연 감소). 감지 실패 시 자동으로 릴레이로 전환됩니다. \"LAN 직접 연결\"을 함께 켜야 하며 페어링 전에는 적용되지 않습니다.",
        connectionMethodTitle = "현재 연결 방식",
    )

    fun resolveLang(localeTag: String?): String = SessionOrderCopy.resolveLang(localeTag)

    fun forLocale(localeTag: String?): TransportStrings = textsFor(resolveLang(localeTag))

    fun textsFor(lang: String): TransportStrings = when (lang) {
        LANG_ZH_TW -> zhTw
        LANG_EN -> en
        LANG_KO -> ko
        else -> zhHans
    }
}

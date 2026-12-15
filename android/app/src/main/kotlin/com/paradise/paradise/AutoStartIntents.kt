// Manufacturer auto-start settings intents (audit Low, batch
// 11). Auto-start has no Android API; each OEM hides it in its
// own settings activity. This is the pure candidate list (no
// Android imports, JVM-tested); ParadiseSmsChannel tries each
// in order and falls back to the generic app-settings page
// when none resolves on this device.

package com.paradise.paradise

/** One known OEM auto-start settings screen. */
data class AutoStartCandidate(
    val manufacturer: String,
    val packageName: String,
    val className: String
)

object AutoStartIntents {

    /** Known screens, most common first. A candidate whose
     * package is absent simply fails to resolve and the next
     * is tried, so listing another brand's screen is harmless. */
    val CANDIDATES: List<AutoStartCandidate> = listOf(
        // Xiaomi / Redmi / POCO (MIUI/HyperOS)
        AutoStartCandidate(
            "xiaomi",
            "com.miui.securitycenter",
            "com.miui.permcenter.autostart.AutoStartManagementActivity"
        ),
        // Oppo / Realme (ColorOS)
        AutoStartCandidate(
            "oppo",
            "com.coloros.safecenter",
            "com.coloros.safecenter.permission.startup.StartupAppListActivity"
        ),
        AutoStartCandidate(
            "oppo",
            "com.oppo.safe",
            "com.oppo.safe.permission.startup.StartupAppListActivity"
        ),
        // Vivo (Funtouch/OriginOS)
        AutoStartCandidate(
            "vivo",
            "com.vivo.permissionmanager",
            "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"
        ),
        // Huawei / Honor (EMUI/MagicOS)
        AutoStartCandidate(
            "huawei",
            "com.huawei.systemmanager",
            "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"
        ),
        AutoStartCandidate(
            "huawei",
            "com.huawei.systemmanager",
            "com.huawei.systemmanager.optimize.process.ProtectActivity"
        ),
        // Samsung (One UI battery / auto-run)
        AutoStartCandidate(
            "samsung",
            "com.samsung.android.lool",
            "com.samsung.android.sm.ui.battery.BatteryActivity"
        ),
        // Asus (ZenUI)
        AutoStartCandidate(
            "asus",
            "com.asus.mobilemanager",
            "com.asus.mobilemanager.autostart.AutoStartActivity"
        ),
        // OnePlus (OxygenOS)
        AutoStartCandidate(
            "oneplus",
            "com.oneplus.security",
            "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity"
        ),
        // Letv / LeEco
        AutoStartCandidate(
            "letv",
            "com.letv.android.letvsafe",
            "com.letv.android.letvsafe.AutobootManageActivity"
        )
    )

    /** Candidates for [manufacturer] first (case-insensitive,
     * substring match so "Xiaomi" and "Redmi" style values
     * still order sensibly), then the rest as fallbacks. */
    fun orderedFor(manufacturer: String): List<AutoStartCandidate> {
        val m = manufacturer.lowercase()
        val (mine, rest) = CANDIDATES.partition {
            m.contains(it.manufacturer) || it.manufacturer.contains(m) &&
                m.isNotEmpty()
        }
        return mine + rest
    }
}

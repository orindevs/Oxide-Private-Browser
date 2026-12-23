package org.oxide.browser

import android.app.ActivityManager
import android.content.Context
import android.os.Build

/**
 * Live engine status for the Debug logs screen ("getDiagnosticSnapshot"). Holds ids, counts and sizes
 * only: no address and no page text. [build] runs on the main thread. The extension list is live, so the reply can
 * arrive a moment later through [onReady].
 */
object DiagnosticSnapshot {
    fun build(context: Context, onReady: (Map<String, Any?>) -> Unit) {
        val base = LinkedHashMap<String, Any?>()
        base["sdkInt"] = Build.VERSION.SDK_INT
        base["geckoView"] = GeckoEngine.GECKO_VIEW_VERSION
        base["activeTabId"] = TabManager.activeTabId() ?: ""
        val surface = GeckoPageBridge.surfaceForDiagnostics()
        base["surfaceAttached"] = surface != null && surface.current != null && surface.view.isAttachedToWindow
        base["surfaceSize"] = if (surface == null) "none" else "${surface.view.width} x ${surface.view.height}"
        base["liveTabCount"] = TabManager.liveCount()
        base["trrMode"] = GeckoEngine.lastTrrMode()
        base["availMemMb"] = availMemMb(context)
        val runtime = GeckoEngine.runtimeOrNull()
        if (runtime == null) {
            base["engineStarted"] = false
            base["enabledExtensions"] = emptyList<String>()
            onReady(base)
            return
        }
        base["engineStarted"] = true
        runtime.webExtensionController.list().accept(
            { exts ->
                base["enabledExtensions"] = (exts ?: emptyList()).filter { it.metaData?.enabled == true }.map { it.id }
                onReady(base)
            },
            { error ->
                base["enabledExtensions"] = emptyList<String>()
                base["extensionError"] = error?.javaClass?.simpleName ?: "error"
                onReady(base)
            },
        )
    }

    /** Available memory in MB, or -1 when the system will not say. */
    private fun availMemMb(context: Context): Long = runCatching {
        val info = ActivityManager.MemoryInfo()
        context.getSystemService(ActivityManager::class.java)?.getMemoryInfo(info)
        info.availMem / (1024L * 1024L)
    }.getOrDefault(-1L)
}

package org.oxide.browser

// BOOT_DEBUG (temporary): recovery viewer for oxide_boot.txt. A plain Activity: no Flutter, no GeckoView, no
// app theme. It runs in its own process (":bootlog") so it still opens when the main Oxide process is frozen or dead.
// Opened by the "Boot Logs" launcher shortcut, or by the watchdog in MainActivity. Remove before release with BootLogger.
// Manifest: android:process=":bootlog", taskAffinity="", excludeFromRecents="true", exported="true" (the file holds only
// lifecycle names, timings and booleans, see BootLogger). Share uses text extras, so no FileProvider is needed.
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import android.graphics.Typeface

class BootLogActivity : Activity() {
    private lateinit var body: TextView
    private lateinit var scroll: ScrollView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // BOOT_DEBUG: dark red, not black, so the viewer itself is never mistaken for the black screen.
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#2A0B0B"))
            setPadding(dp(10), dp(28), dp(10), dp(10))
        }

        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        row.addView(button("Copy") { copyToClipboard() })
        row.addView(button("Share") { share() })
        row.addView(button("Clear") { clearLog() })
        root.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        body = TextView(this).apply {
            typeface = Typeface.MONOSPACE
            setTextColor(Color.WHITE)
            setTextIsSelectable(true)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setPadding(dp(4), dp(6), dp(4), dp(6))
        }
        scroll = ScrollView(this).apply { addView(body) }
        root.addView(
            scroll,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f),
        )
        setContentView(root)
    }

    override fun onResume() {
        super.onResume()
        reload()
    }

    /**
     * Log file I/O runs off the UI thread, and a release build (BootLogger disabled, this
     * activity absent from the release manifest) shows nothing even if a leftover file exists.
     * Clear still works in that case, to destroy the leftover.
     */
    private fun background(work: () -> Unit) {
        Thread({ runCatching { work() } }, "oxide-bootlog-ui").apply { isDaemon = true }.start()
    }

    /** Shows the tail of the log and scrolls to the newest line. */
    private fun reload() {
        if (!BootLogger.enabled) {
            body.text = "Boot log is disabled in release builds."
            return
        }
        background {
            val text = BootLogger.read(this)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                body.text = if (text.isEmpty()) "No boot log yet." else text
                scroll.post { scroll.fullScroll(View.FOCUS_DOWN) }
            }
        }
    }

    private fun copyToClipboard() {
        background {
            val text = BootLogger.read(this)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                clipboard.setPrimaryClip(ClipData.newPlainText("Oxide boot log", text))
                Toast.makeText(this, "Boot log copied", Toast.LENGTH_SHORT).show()
            }
        }
    }

    /** Text extras only (no FileProvider). read() caps the size, so the binder limit is not reached. */
    private fun share() {
        background {
            val text = BootLogger.read(this)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_SUBJECT, "Oxide boot log")
                    putExtra(Intent.EXTRA_TEXT, text)
                }
                startActivity(Intent.createChooser(intent, "Share boot log"))
            }
        }
    }

    private fun clearLog() {
        background {
            BootLogger.clear(this)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                Toast.makeText(this, "Boot log cleared", Toast.LENGTH_SHORT).show()
                reload()
            }
        }
    }

    private fun button(label: String, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        isAllCaps = false
        setOnClickListener { onClick() }
        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            setMargins(dp(3), 0, dp(3), 0)
        }
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, value.toFloat(), resources.displayMetrics).toInt()
}

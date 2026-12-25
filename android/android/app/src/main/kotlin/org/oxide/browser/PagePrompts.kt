package org.oxide.browser

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.text.InputType
import android.widget.EditText
import android.widget.LinearLayout
import org.mozilla.geckoview.AllowOrDeny
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoSession

/**
 * Native dialogs for the page prompts that GeckoView sends through PromptDelegate.
 *
 * Rules that apply to every prompt:
 * - It is shown on the current Activity (ActivityHolder, a weak reference). With no Activity, it is dismissed at once.
 * - It completes exactly once: on the user's answer, on Cancel, on dismiss, or when the Activity is gone.
 * - Nothing is logged except the prompt kind.
 * - A PRIVATE or TOR session never saves an auth credential (the auth prompt answers without saving).
 * - A popup follows the site policy: when popups are blocked, the popup is denied without a question.
 */
object PagePrompts {

    /** The Activity that can show a dialog now, or null. */
    private fun activity(): Activity? = ActivityHolder.current()

    /** Runs [show] on the main thread with the Activity, or runs [none] when there is no Activity. */
    private fun withActivity(show: (Activity) -> Unit, none: () -> Unit) {
        val a = activity()
        if (a == null) {
            none()
            return
        }
        a.runOnUiThread {
            // The Activity may have finished between the check and the post.
            val now = activity()
            if (now == null) none() else show(now)
        }
    }

    /** Builds a dialog whose dismissal runs [onCancel] exactly once. Returns the dialog so callers can keep it. */
    // Page-supplied text is capped and always subordinate to a
    // browser-added heading, so a page (incl. a cross-origin frame)
    // cannot present its text as a system/browser prompt. Callers that
    // know the requesting origin pass it as [originLabel] (auth does);
    // alert/button/text/choice callers in GeckoEngine should do the same.
    private fun pageDialog(
        a: Activity, title: String?, message: String?, originLabel: String?,
        onCancel: () -> Unit,
    ): AlertDialog.Builder {
        val heading = originLabel?.takeIf { it.isNotBlank() }
            ?: "Website dialog — the text below comes from the page, not Oxide"
        val body = listOf(title?.take(200), message?.take(1000))
            .filter { !it.isNullOrBlank() }.joinToString("\n\n")
        return dialog(a, heading.take(200), body.ifEmpty { null }, onCancel)
    }

    private fun dialog(a: Activity, title: String?, message: String?, onCancel: () -> Unit): AlertDialog.Builder {
        val builder = AlertDialog.Builder(a)
        title?.takeIf { it.isNotEmpty() }?.let { builder.setTitle(it.take(300)) }
        message?.takeIf { it.isNotEmpty() }?.let { builder.setMessage(it.take(2000)) }
        builder.setOnCancelListener { onCancel() }
        return builder
    }

    /** A completion that runs at most once, whatever path reaches it. [onCancel] is the default outcome. */
    private class Once(private val onCancel: () -> Unit) {
        private var done = false

        /** Runs [answer] if nothing has completed yet, else nothing. */
        @Synchronized
        fun run(answer: () -> Unit = onCancel) {
            if (done) return
            done = true
            answer()
        }
    }

    /** Dialogs on screen now. At most one page dialog shows at a time; the rest are dismissed. */
    private val activeDialogs = ArrayList<AlertDialog>()

    /**
     * Shows [dialog] if no other page dialog is up. Returns false (and dismisses through [once])
     * when one already is, so background pages cannot stack dialogs over the shown tab.
     */
    private fun showOne(dialog: AlertDialog, once: Once): Boolean {
        synchronized(activeDialogs) {
            if (activeDialogs.isNotEmpty()) {
                once.run()
                return false
            }
            activeDialogs.add(dialog)
        }
        dialog.setOnDismissListener {
            synchronized(activeDialogs) { activeDialogs.remove(dialog) }
            once.run()
        }
        try {
            dialog.show()
        } catch (_: Throwable) {
            // The activity finished between the check and the show: answer the prompt as dismissed.
            synchronized(activeDialogs) { activeDialogs.remove(dialog) }
            once.run()
            return false
        }
        return true
    }

    /** Activity finishing: every open dialog is dismissed (completing its prompt) and the picker cancelled. */
    fun cancelAll() {
        val open = synchronized(activeDialogs) { ArrayList(activeDialogs) }
        for (dialog in open) runCatching { dialog.dismiss() }
        cancelPendingFile()
    }

    fun alert(prompt: GeckoSession.PromptDelegate.AlertPrompt, done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>, originLabel: String? = null) {
        val once = Once { done.complete(prompt.dismiss()) }
        withActivity({ a ->
            val d = pageDialog(a, prompt.title, prompt.message, originLabel) { once.run() }
                .setPositiveButton("OK") { _, _ -> once.run { done.complete(prompt.dismiss()) } }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    fun button(prompt: GeckoSession.PromptDelegate.ButtonPrompt, done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>, originLabel: String? = null) {
        val once = Once { done.complete(prompt.dismiss()) }
        withActivity({ a ->
            val d = pageDialog(a, prompt.title, prompt.message, originLabel) { once.run() }
                .setPositiveButton("OK") { _, _ ->
                    once.run { done.complete(prompt.confirm(GeckoSession.PromptDelegate.ButtonPrompt.Type.POSITIVE)) }
                }
                .setNegativeButton("Cancel") { _, _ ->
                    once.run { done.complete(prompt.confirm(GeckoSession.PromptDelegate.ButtonPrompt.Type.NEGATIVE)) }
                }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    fun text(prompt: GeckoSession.PromptDelegate.TextPrompt, done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>, originLabel: String? = null) {
        val once = Once { done.complete(prompt.dismiss()) }
        withActivity({ a ->
            val field = EditText(a).apply {
                inputType = InputType.TYPE_CLASS_TEXT
                setText(prompt.defaultValue ?: "")
            }
            val container = LinearLayout(a).apply { setPadding(48, 16, 48, 0); addView(field) }
            val d = pageDialog(a, prompt.title, prompt.message, originLabel) { once.run() }
                .setView(container)
                .setPositiveButton("OK") { _, _ ->
                    once.run { done.complete(prompt.confirm(field.text.toString())) }
                }
                .setNegativeButton("Cancel") { _, _ -> once.run() }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    fun choice(prompt: GeckoSession.PromptDelegate.ChoicePrompt, done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>, originLabel: String? = null) {
        val once = Once { done.complete(prompt.dismiss()) }
        withActivity({ a ->
            val choices = prompt.choices.orEmpty()
            val labels = choices.take(100).map { (it.label ?: "").take(200) }.toTypedArray()
            val builder = pageDialog(a, prompt.title, prompt.message, originLabel) { once.run() }
            if (prompt.type == GeckoSession.PromptDelegate.ChoicePrompt.Type.MULTIPLE) {
                val checked = BooleanArray(choices.size) { choices[it].selected }
                builder.setMultiChoiceItems(labels, checked) { _, i, on -> checked[i] = on }
                    .setPositiveButton("OK") { _, _ ->
                        once.run {
                            val picked = choices.filterIndexed { i, _ -> checked[i] }.toTypedArray()
                            done.complete(prompt.confirm(picked))
                        }
                    }
            } else {
                builder.setItems(labels) { _, i -> once.run { done.complete(prompt.confirm(choices[i])) } }
            }
            builder.setNegativeButton("Cancel") { _, _ -> once.run() }
            val d = builder.create()
            showOne(d, once)
        }, { once.run() })
    }

    fun auth(prompt: GeckoSession.PromptDelegate.AuthPrompt, memoryOnly: Boolean, originLabel: String,
             done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>) {
        val once = Once { done.complete(prompt.dismiss()) }
        withActivity({ a ->
            val user = EditText(a).apply { hint = "Username"; inputType = InputType.TYPE_CLASS_TEXT }
            val pass = EditText(a).apply { hint = "Password"; inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD }
            val container = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(48, 16, 48, 0); addView(user); addView(pass) }
            // The verified origin (scheme and host of the requesting tab, added by Oxide) is shown
            // first; the page-supplied title/message follows and is never the only identification.
            val heading = listOf(originLabel, prompt.title, prompt.message)
                .filter { !it.isNullOrBlank() }.joinToString("\n")
            val d = dialog(a, "Sign in", heading) { once.run() }
                .setView(container)
                .setPositiveButton("Sign in") { _, _ ->
                    // The answer is given for this request only. Oxide never asks GeckoView to store it, on any tab kind.
                    once.run { done.complete(prompt.confirm(user.text.toString(), pass.text.toString())) }
                }
                .setNegativeButton("Cancel") { _, _ -> once.run() }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    fun color(prompt: GeckoSession.PromptDelegate.ColorPrompt, done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>) {
        // A plain colour dialog: the page's default colour is kept unless the user types a #rrggbb value.
        val once = Once { done.complete(prompt.dismiss()) }
        withActivity({ a ->
            val field = EditText(a).apply { setText(prompt.defaultValue ?: "#000000"); inputType = InputType.TYPE_CLASS_TEXT }
            val container = LinearLayout(a).apply { setPadding(48, 16, 48, 0); addView(field) }
            val d = dialog(a, "Choose a colour", null) { once.run() }
                .setView(container)
                .setPositiveButton("OK") { _, _ ->
                    val value = field.text.toString().trim()
                    if (Regex("^#[0-9a-fA-F]{6}$").matches(value)) once.run { done.complete(prompt.confirm(value)) }
                    else once.run { done.complete(prompt.dismiss()) }
                }
                .setNegativeButton("Cancel") { _, _ -> once.run() }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    fun dateTime(prompt: GeckoSession.PromptDelegate.DateTimePrompt, done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>) {
        // Date and time entry is typed (yyyy-mm-dd or hh:mm). An empty or wrong value is dismissed.
        val once = Once { done.complete(prompt.dismiss()) }
        withActivity({ a ->
            val field = EditText(a).apply { setText(prompt.defaultValue ?: ""); inputType = InputType.TYPE_CLASS_TEXT }
            val container = LinearLayout(a).apply { setPadding(48, 16, 48, 0); addView(field) }
            val d = dialog(a, "Choose a value", null) { once.run() }
                .setView(container)
                .setPositiveButton("OK") { _, _ ->
                    val value = field.text.toString().trim()
                    if (value.isNotEmpty()) once.run { done.complete(prompt.confirm(value)) } else once.run { done.complete(prompt.dismiss()) }
                }
                .setNegativeButton("Cancel") { _, _ -> once.run() }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    /**
     * beforeunload and repost. The user answers Allow (leave or resubmit) or Stay. Cancel, dismiss and a missing
     * Activity all answer Stay (DENY), so the page is not left.
     */
    fun allowOrDeny(title: String, message: String, positive: String, done: GeckoResult<AllowOrDeny>) {
        val once = Once { done.complete(AllowOrDeny.DENY) }
        withActivity({ a ->
            val d = dialog(a, title, message) { once.run() }
                .setPositiveButton(positive) { _, _ -> once.run { done.complete(AllowOrDeny.ALLOW) } }
                .setNegativeButton("Stay") { _, _ -> once.run() }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    /** A popup asks Allow or Deny. With popups blocked by site policy, the answer is Deny with no question. */
    fun popup(targetUri: String?, blocked: Boolean, done: GeckoResult<AllowOrDeny>) {
        if (blocked) {
            done.complete(AllowOrDeny.DENY)
            return
        }
        val once = Once { done.complete(AllowOrDeny.DENY) }
        withActivity({ a ->
            // Only the host is shown, never the full popup address.
            val host = android.net.Uri.parse(targetUri ?: "").host ?: "a new window"
            val d = dialog(a, "Open pop-up?", "Allow $host to open a pop-up window?") { once.run() }
                .setPositiveButton("Allow") { _, _ -> once.run { done.complete(AllowOrDeny.ALLOW) } }
                .setNegativeButton("Block") { _, _ -> once.run() }
                .create()
            showOne(d, once)
        }, { once.run() })
    }

    /** The page file picker that is open now. Only one runs at a time, and it always completes exactly once. */
    private class PendingFile(
        val prompt: GeckoSession.PromptDelegate.FilePrompt,
        val done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>,
    )

    private var pendingFile: PendingFile? = null

    /** Request code for the page picker. MainActivity routes its result to [onFileResult]. */
    const val REQUEST_FILE = 4004

    @Synchronized
    private fun takePendingFile(): PendingFile? {
        val p = pendingFile
        pendingFile = null
        return p
    }

    @Synchronized
    private fun setPendingFile(p: PendingFile) {
        pendingFile = p
    }

    /**
     * A page file input. Opens the system document picker on the current Activity: the file picker for a file
     * input, the folder (document tree) picker for a folder input. A missing Activity, a failed launch, a cancelled
     * picker and an Activity that finishes all dismiss the prompt.
     */
    fun file(prompt: GeckoSession.PromptDelegate.FilePrompt, done: GeckoResult<GeckoSession.PromptDelegate.PromptResponse>) {
        // One picker at a time. A second file prompt while a picker is open is dismissed at once:
        // the system picker already on screen cannot be cancelled, and stacking a second one would
        // deliver its result to the wrong page.
        synchronized(this) {
            if (pendingFile != null) {
                done.complete(prompt.dismiss())
                return
            }
        }
        val a = activity()
        if (a == null) {
            done.complete(prompt.dismiss())
            return
        }
        a.runOnUiThread {
            val now = activity()
            if (now == null) {
                done.complete(prompt.dismiss())
                return@runOnUiThread
            }
            val multiple = prompt.type == GeckoSession.PromptDelegate.FilePrompt.Type.MULTIPLE
            val folder = prompt.type == GeckoSession.PromptDelegate.FilePrompt.Type.FOLDER
            val mimes = prompt.mimeTypes?.filter { it.isNotBlank() }.orEmpty()
            val intent = if (folder) {
                // A folder input: the document tree picker. The result is one tree URI.
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    // Read + persistable + prefix, so the tree grant covers enumerating children.
                    addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                    )
                }
            } else {
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = if (mimes.size == 1) mimes[0] else "*/*"
                    if (mimes.size > 1) putExtra(Intent.EXTRA_MIME_TYPES, mimes.toTypedArray())
                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)
                }
            }
            setPendingFile(PendingFile(prompt, done))
            // The picker is a separate screen: burn-on-exit must not wipe while it is open.
            ExternalLaunch.begin()
            try {
                @Suppress("DEPRECATION")
                now.startActivityForResult(intent, REQUEST_FILE)
            } catch (e: Exception) {
                ExternalLaunch.cancelOne()
                takePendingFile()?.done?.complete(prompt.dismiss())
            }
        }
    }

    /** MainActivity passes the picker result here. Completes the pending prompt once. */
    fun onFileResult(context: Context, resultCode: Int, data: Intent?) {
        val pending = takePendingFile() ?: return
        ExternalLaunch.cancelOne()
        if (resultCode == Activity.RESULT_OK && pending.prompt.type == GeckoSession.PromptDelegate.FilePrompt.Type.FOLDER) {
            val treeUri = data?.data
            // Read only: a folder upload never needs a retained write grant.
            val grantFlags = (data?.flags ?: 0) and Intent.FLAG_GRANT_READ_URI_PERMISSION
            if (treeUri != null && grantFlags != 0) {
                runCatching { context.contentResolver.takePersistableUriPermission(treeUri, grantFlags) }
            }
        }
        val picked = mutableListOf<Uri>()
        if (resultCode == Activity.RESULT_OK) {
            data?.data?.let { picked.add(it) }
            data?.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) clip.getItemAt(i)?.uri?.let { picked.add(it) }
            }
        }
        val uris = picked.distinct().let { if (pending.prompt.type == GeckoSession.PromptDelegate.FilePrompt.Type.MULTIPLE) it else it.take(1) }
        if (uris.isEmpty()) {
            pending.done.complete(pending.prompt.dismiss())
        } else {
            pending.done.complete(pending.prompt.confirm(context, uris.toTypedArray()))
        }
    }

    /** Called when the Activity finishes while a picker is open, so the page is not left waiting. */
    fun cancelPendingFile() {
        takePendingFile()?.let {
            ExternalLaunch.cancelOne()
            it.done.complete(it.prompt.dismiss())
        }
    }
}

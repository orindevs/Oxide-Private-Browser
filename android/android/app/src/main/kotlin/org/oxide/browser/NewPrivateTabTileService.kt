package org.oxide.browser

import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.service.quicksettings.TileService

/** Quick Settings tile that opens a new private tab. Uses the same oxide:// route as the app-icon shortcut. */
class NewPrivateTabTileService : TileService() {
    override fun onClick() {
        super.onClick()
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("oxide://new-private-tab"))
            .setClass(this, MainActivity::class.java)
        if (Build.VERSION.SDK_INT >= 34) {
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, flags))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}

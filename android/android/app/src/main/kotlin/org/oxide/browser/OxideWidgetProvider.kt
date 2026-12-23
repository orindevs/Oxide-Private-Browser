package org.oxide.browser

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews

/** Home-screen widget with two one-tap actions, using the same oxide:// route as the app-icon shortcuts. */
class OxideWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, appWidgetIds: IntArray) {
        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.widget_oxide)
            views.setOnClickPendingIntent(R.id.btn_new_private, open(context, "oxide://new-private-tab", 1))
            views.setOnClickPendingIntent(R.id.btn_search, open(context, "oxide://search", 2))
            manager.updateAppWidget(id, views)
        }
    }

    private fun open(ctx: Context, url: String, requestCode: Int): PendingIntent {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).setClass(ctx, MainActivity::class.java)
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        return PendingIntent.getActivity(ctx, requestCode, intent, flags)
    }
}

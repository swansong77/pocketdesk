package dev.pocketdesk.pocketdesk_client

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews
import org.json.JSONObject

class PocketDeskWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val raw = prefs.getString("flutter.pd_widget_summary_v1", null)
        var title = "PocketDesk"
        var subtitle = "Tap to open"
        var deepLink = "pocketdesk://home"

        if (raw != null) {
            try {
                val obj = JSONObject(raw)
                title = obj.optString("name", "PocketDesk")
                val status = obj.optString("status", "offline")
                val path = obj.optString("path", "LAN")
                subtitle = "$status · $path"
                deepLink = obj.optString("deep_link", deepLink)
            } catch (_: Exception) {}
        }

        for (widgetId in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.pocketdesk_widget)
            views.setTextViewText(R.id.widget_title, title)
            views.setTextViewText(R.id.widget_subtitle, subtitle)

            val launchIntent = Intent(Intent.ACTION_VIEW, Uri.parse(deepLink))
            val pending = PendingIntent.getActivity(
                context,
                widgetId,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_root, pending)
            appWidgetManager.updateAppWidget(widgetId, views)
        }
    }
}

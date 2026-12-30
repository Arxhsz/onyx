package app.onyx.client

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo

/** Keeps the connection open while a reply is being written and the app is not on the screen. It ends with the reply. */
class Working : Service() {
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Alerts.channels(this)
        val note = Notification.Builder(this, Alerts.WORKING).setSmallIcon(R.drawable.note).setContentTitle("Onyx is working")
            .setContentText("You hear from it when the reply is there").setContentIntent(Alerts.open(this, "")).setOngoing(true).build()
        startForeground(1, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()  // Android allows six hours a day
}

object Alerts {
    const val WORKING = "working"
    private const val REPLIES = "replies"

    fun channels(at: Context) {
        val all = at.getSystemService(NotificationManager::class.java)
        all.createNotificationChannel(NotificationChannel(REPLIES, "Replies and questions", NotificationManager.IMPORTANCE_HIGH).apply {
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 30, 70, 30)
        })
        all.createNotificationChannel(NotificationChannel(WORKING, "While it works", NotificationManager.IMPORTANCE_LOW))
    }

    fun open(at: Context, chat: String): PendingIntent = PendingIntent.getActivity(
        at, chat.hashCode(), Intent(at, MainActivity::class.java).putExtra("chat", chat).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    fun show(at: Context, title: String, words: String, chat: String) {
        channels(at)
        val note = Notification.Builder(at, REPLIES).setSmallIcon(R.drawable.note).setContentTitle(title.take(120)).setContentText(words.take(300))
            .setContentIntent(open(at, chat)).setAutoCancel(true).build()
        at.getSystemService(NotificationManager::class.java).notify(chat, 2, note)
    }
}

package dev.paopen.pa_mobile

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import com.google.android.gms.auth.api.phone.SmsRetriever
import com.google.android.gms.common.api.Status
import io.flutter.plugin.common.MethodChannel

internal class SmsConsent(private val activity: Activity, private val visible: () -> Boolean) {
    private var reply: MethodChannel.Result? = null
    private var listening = false
    private var awaitingConsent = false

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != SmsRetriever.SMS_RETRIEVED_ACTION || reply == null) return
            val status = readParcelable(intent, SmsRetriever.EXTRA_STATUS, Status::class.java)
            val consent = readParcelable(intent, SmsRetriever.EXTRA_CONSENT_INTENT, Intent::class.java)
            if (status?.isSuccess == true && consent != null && visible()) {
                stopListening()
                awaitingConsent = true
                try {
                    activity.startActivityForResult(consent, REQUEST)
                } catch (_: android.content.ActivityNotFoundException) {
                    awaitingConsent = false
                    finish(null)
                }
            } else {
                finish(null)
            }
        }
    }

    @Suppress("DEPRECATION")
    fun start(result: MethodChannel.Result) {
        if (reply != null || awaitingConsent || !visible()) {
            result.success(null)
            return
        }
        val filter = IntentFilter(SmsRetriever.SMS_RETRIEVED_ACTION)
        if (Build.VERSION.SDK_INT >= 33) {
            activity.registerReceiver(receiver, filter, SmsRetriever.SEND_PERMISSION, null, Context.RECEIVER_EXPORTED)
        } else {
            activity.registerReceiver(receiver, filter, SmsRetriever.SEND_PERMISSION, null)
        }
        listening = true
        reply = result
        SmsRetriever.getClient(activity).startSmsUserConsent(null).addOnFailureListener {
            if (reply === result) finish(null)
        }
    }

    fun result(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST) return
        awaitingConsent = false
        val code = if (resultCode == Activity.RESULT_OK && reply != null) {
            data?.getStringExtra(SmsRetriever.EXTRA_SMS_MESSAGE)
                ?.let { CODE.findAll(it).map { match -> match.value }.distinct().singleOrNull() }
        } else null
        finish(code)
    }

    fun finish(code: String?) {
        stopListening()
        val result = reply
        reply = null
        result?.success(code)
    }

    private fun stopListening() {
        if (!listening) return
        listening = false
        activity.unregisterReceiver(receiver)
    }

    @Suppress("DEPRECATION")
    private fun <T : android.os.Parcelable> readParcelable(intent: Intent, key: String, type: Class<T>): T? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(key, type)
        else intent.getParcelableExtra<T>(key)

    companion object {
        private const val REQUEST = 7101
        private val CODE = Regex("(?<![0-9])[0-9]{4,10}(?![0-9])")
    }
}

package dev.paopen.pa_mobile

import android.content.Context
import android.os.BatteryManager
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Bounded fallback for missed foreground service starts. No new Flutter engine or independent client. */
class NativeSyncWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    override fun doWork(): Result {
        val app = applicationContext
        val start = System.currentTimeMillis()
        val prefs = app.getSharedPreferences("pa_sync", Context.MODE_PRIVATE)
        if (!prefs.contains("native")) return Result.success()
        val battery = app.getSystemService(BatteryManager::class.java)
        val charge = battery.getLongProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER)
        val finished = CountDownLatch(1)
        var success = false
        PaRuntime.runtime(app).recover { ok ->
            success = ok
            finished.countDown()
        }
        val done = finished.await(50, TimeUnit.SECONDS) && success
        PaRuntime.runtime(app).trace.add(if (done) "worker_done" else "worker_retry", delay = System.currentTimeMillis() - start)
        val endCharge = battery.getLongProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER)
        prefs.edit().putLong("workerStart", start)
            .putLong("workerDelayMs", (start - prefs.getLong("workerStart", start) - 900000L).coerceAtLeast(0))
            .putLong("workerMs", System.currentTimeMillis() - start)
            .putBoolean("workerSuccess", done)
            .putLong("deviceChargeChangeUAh", if (charge >= 0 && endCharge >= 0) endCharge - charge else Long.MIN_VALUE)
            .apply()
        return if (done) Result.success() else Result.retry()
    }

    companion object {
        private const val NAME = "pa-native-sync"
        fun schedule(context: Context) {
            val request = PeriodicWorkRequestBuilder<NativeSyncWorker>(15, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, request)
        }
        fun cancel(context: Context) { WorkManager.getInstance(context).cancelUniqueWork(NAME) }
    }
}

package com.photovault.photovault_flutter_new

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.work.ExistingWorkPolicy
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        NativeLogger.log(
            context = context,
            area = "BOOT",
            message = "Broadcast received action=${intent.action}",
        )
        if (intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            NativeLogger.log(
                context = context,
                area = "BOOT",
                message = "Starting foreground service and scheduling workers",
            )
            ForegroundUploadService.start(context)
            val request = OneTimeWorkRequestBuilder<BootSyncKickWorker>().build()
            val periodicRequest = PeriodicWorkRequestBuilder<BootSyncKickWorker>(
                15,
                TimeUnit.MINUTES,
            )
                .setInitialDelay(15, TimeUnit.MINUTES)
                .build()

            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                "photovault.mediastore.scan.periodic",
                ExistingPeriodicWorkPolicy.KEEP,
                periodicRequest,
            )
            WorkManager.getInstance(context).enqueueUniqueWork(
                "photovault.boot.kick",
                ExistingWorkPolicy.REPLACE,
                request,
            )
            NativeLogger.log(
                context = context,
                area = "BOOT",
                message = "Workers scheduled one_shot=photovault.boot.kick periodic=photovault.mediastore.scan.periodic",
            )
        }
    }
}

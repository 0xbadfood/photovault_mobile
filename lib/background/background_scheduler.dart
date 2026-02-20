import 'dart:ui' as ui;

import 'package:workmanager/workmanager.dart';
import 'package:flutter/widgets.dart';

import '../logging/client_logger.dart';
import 'foreground_notification_service.dart';
import 'background_sync_runner.dart';

const String pvPeriodicSyncTask = 'photovault.periodic.sync';
const String pvOneShotSyncTask = 'photovault.oneshot.sync';
const String pvPeriodicUniqueName = 'photovault.periodic.unique';
const String pvFastTestUniqueName = 'photovault.fast.test.unique';
const String pvManualOneShotUniqueName = 'photovault.oneshot.unique';
const bool pvFastTestScheduleEnabled = true;
const Duration pvFastTestInterval = Duration(minutes: 2);

@pragma('vm:entry-point')
void backgroundSyncCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    ui.DartPluginRegistrant.ensureInitialized();

    final knownTask = task == pvPeriodicSyncTask ||
        task == pvOneShotSyncTask ||
        task == pvFastTestUniqueName ||
        task == pvManualOneShotUniqueName ||
        task == pvPeriodicUniqueName;

    if (knownTask) {
      final notifier = ForegroundNotificationService();
      try {
        await ClientLogger.instance.log(
          tag: 'BG',
          message: 'Worker start task=$task',
        );
        try {
          await notifier.showOngoing(
            title: 'PhotoVault Sync',
            body: 'Background upload in progress',
          );
        } catch (e, st) {
          await ClientLogger.instance.log(
            tag: 'BG',
            message: 'notifier.show failed: $e\n$st',
          );
        }

        await BackgroundSyncRunner().runOnce();

        try {
          await notifier.clear();
        } catch (e, st) {
          await ClientLogger.instance.log(
            tag: 'BG',
            message: 'notifier.clear failed: $e\n$st',
          );
        }
        if (pvFastTestScheduleEnabled) {
          await Workmanager().registerOneOffTask(
            pvFastTestUniqueName,
            pvOneShotSyncTask,
            existingWorkPolicy: ExistingWorkPolicy.replace,
            constraints: Constraints(networkType: NetworkType.connected),
            backoffPolicy: BackoffPolicy.exponential,
            backoffPolicyDelay: const Duration(minutes: 1),
            initialDelay: pvFastTestInterval,
          );
        }
        await ClientLogger.instance.log(
          tag: 'BG',
          message: 'Worker success task=$task',
        );
        return true;
      } catch (e, st) {
        try {
          await notifier.clear();
        } catch (_) {}
        if (pvFastTestScheduleEnabled) {
          await Workmanager().registerOneOffTask(
            pvFastTestUniqueName,
            pvOneShotSyncTask,
            existingWorkPolicy: ExistingWorkPolicy.replace,
            constraints: Constraints(networkType: NetworkType.connected),
            backoffPolicy: BackoffPolicy.exponential,
            backoffPolicyDelay: const Duration(minutes: 1),
            initialDelay: pvFastTestInterval,
          );
        }
        await ClientLogger.instance.log(
          tag: 'BG',
          message: 'sync failed task=$task error=$e\n$st',
        );
        return false;
      }
    }
    if (pvFastTestScheduleEnabled) {
      await Workmanager().registerOneOffTask(
        pvFastTestUniqueName,
        pvOneShotSyncTask,
        existingWorkPolicy: ExistingWorkPolicy.replace,
        constraints: Constraints(networkType: NetworkType.connected),
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 1),
        initialDelay: pvFastTestInterval,
      );
    }
    return true;
  });
}

class BackgroundScheduler {
  Future<void> ensureScheduled() async {
    if (pvFastTestScheduleEnabled) {
      await Workmanager().cancelByUniqueName(pvPeriodicUniqueName);
      await Workmanager().registerOneOffTask(
        pvFastTestUniqueName,
        pvOneShotSyncTask,
        existingWorkPolicy: ExistingWorkPolicy.replace,
        constraints: Constraints(networkType: NetworkType.connected),
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 1),
        initialDelay: pvFastTestInterval,
      );
      return;
    }

    await Workmanager().registerPeriodicTask(
      pvPeriodicUniqueName,
      pvPeriodicSyncTask,
      frequency: const Duration(minutes: 15),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 1),
      initialDelay: const Duration(minutes: 1),
    );

    await Workmanager().cancelByUniqueName(pvFastTestUniqueName);
  }

  Future<void> triggerNow() async {
    await Workmanager().registerOneOffTask(
      pvManualOneShotUniqueName,
      pvOneShotSyncTask,
      existingWorkPolicy: ExistingWorkPolicy.replace,
      constraints: Constraints(networkType: NetworkType.connected),
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 1),
    );
  }

  Future<void> cancelAll() async {
    await Workmanager().cancelAll();
  }
}

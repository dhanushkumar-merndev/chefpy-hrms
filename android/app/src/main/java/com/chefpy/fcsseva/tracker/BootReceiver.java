package com.chefpy.fcsseva.tracker;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Restarts the tracker after the phone restarts or the app is updated, if the person is signed in. */
public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context ctx, Intent intent) {
        Prefs p = new Prefs(ctx);
        if (p.consented() && p.token() != null && TrackerService.hasUsageAccess(ctx)) TrackerService.start(ctx);
    }
}

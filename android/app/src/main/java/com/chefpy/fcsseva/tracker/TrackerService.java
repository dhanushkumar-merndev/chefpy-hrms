package com.chefpy.fcsseva.tracker;

import android.app.AppOpsManager;
import android.app.KeyguardManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.app.usage.UsageEvents;
import android.app.usage.UsageStatsManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.media.AudioManager;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.PowerManager;
import android.os.Process;

import org.json.JSONObject;

/**
 * Runs while the person is signed in. Once a minute it sends the app in use and whether the phone is
 * being used. The server stores it only while the person is checked in to FCS - SEVA.
 */
public class TrackerService extends Service {
    static final String CHANNEL = "tracker";
    static final int NOTE_ID = 7;
    static final long EVERY_MS = 60_000L;
    static final long ACTIVE_WINDOW_MS = 5 * 60_000L;

    private HandlerThread thread;
    private Handler handler;
    private final Runnable tick = new Runnable() {
        @Override public void run() {
            sample();
            if (handler != null) handler.postDelayed(this, EVERY_MS);
        }
    };

    static void start(Context ctx) {
        Intent i = new Intent(ctx, TrackerService.class);
        if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i); else ctx.startService(i);
    }

    static void stop(Context ctx) { ctx.stopService(new Intent(ctx, TrackerService.class)); }

    static boolean hasUsageAccess(Context ctx) {
        AppOpsManager ops = (AppOpsManager) ctx.getSystemService(Context.APP_OPS_SERVICE);
        int mode = Build.VERSION.SDK_INT >= 29
                ? ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), ctx.getPackageName())
                : ops.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), ctx.getPackageName());
        return mode == AppOpsManager.MODE_ALLOWED;
    }

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override
    public void onCreate() {
        super.onCreate();
        NotificationManager nm = getSystemService(NotificationManager.class);
        NotificationChannel ch = new NotificationChannel(CHANNEL, "Work tracker", NotificationManager.IMPORTANCE_LOW);
        ch.setDescription("Shows while FCS - SEVA Tracker is on");
        ch.setShowBadge(false);
        nm.createNotificationChannel(ch);
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        Notification n = note("Starting…");
        if (Build.VERSION.SDK_INT >= 34) startForeground(NOTE_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        else startForeground(NOTE_ID, n);
        if (thread == null) {
            thread = new HandlerThread("tracker");
            thread.start();
            handler = new Handler(thread.getLooper());
            handler.post(tick);
        }
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        if (handler != null) handler.removeCallbacksAndMessages(null);
        if (thread != null) thread.quitSafely();
        handler = null;
        thread = null;
        super.onDestroy();
    }

    private Notification note(String text) {
        Intent open = new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
        PendingIntent pi = PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        return new Notification.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat)
                .setContentTitle("FCS - SEVA Tracker is on")
                .setContentText(text)
                .setStyle(new Notification.BigTextStyle().bigText(text))
                .setContentIntent(pi)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build();
    }

    private void update(String text) {
        new Prefs(this).setStatus(text);
        getSystemService(NotificationManager.class).notify(NOTE_ID, note(text));
    }

    /** One sample: which app is in front, and is the phone in use right now. */
    private void sample() {
        Prefs prefs = new Prefs(this);
        String token = prefs.token();
        if (token == null) { stopSelf(); return; }

        long now = System.currentTimeMillis();
        PowerManager pm = (PowerManager) getSystemService(Context.POWER_SERVICE);
        KeyguardManager km = (KeyguardManager) getSystemService(Context.KEYGUARD_SERVICE);
        AudioManager am = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
        boolean screenOn = pm != null && pm.isInteractive();
        boolean locked = km != null && km.isKeyguardLocked();
        int mode = am == null ? AudioManager.MODE_NORMAL : am.getMode();
        boolean inCall = mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION;

        String pkg = null;
        long lastUse = 0;
        if (hasUsageAccess(this)) {
            UsageStatsManager usm = (UsageStatsManager) getSystemService(Context.USAGE_STATS_SERVICE);
            UsageEvents ev = usm.queryEvents(now - 15 * 60_000L, now);
            UsageEvents.Event e = new UsageEvents.Event();
            while (ev.hasNextEvent()) {
                ev.getNextEvent(e);
                int t = e.getEventType();
                if (t == UsageEvents.Event.ACTIVITY_RESUMED) { pkg = e.getPackageName(); lastUse = Math.max(lastUse, e.getTimeStamp()); }
                else if (t == 7 /* USER_INTERACTION */ || t == UsageEvents.Event.ACTIVITY_PAUSED
                        || t == UsageEvents.Event.KEYGUARD_HIDDEN || t == UsageEvents.Event.SCREEN_INTERACTIVE) {
                    lastUse = Math.max(lastUse, e.getTimeStamp());
                }
            }
        }

        boolean active;
        String app;
        String title;
        if (inCall) {
            active = true; app = "Phone call"; title = "Phone: on a call";
        } else if (!screenOn) {
            active = false; app = "Screen off"; title = "Phone: screen off";
        } else if (locked) {
            active = false; app = "Locked"; title = "Phone: locked";
        } else {
            // screen on and unlocked: active if something was used in the last 5 minutes
            // (some phones report few events, so a fresh unlock or app switch counts too)
            active = lastUse == 0 || now - lastUse < ACTIVE_WINDOW_MS;
            app = pkg == null ? "Phone" : label(pkg);
            title = "Phone: " + (pkg == null ? "android" : pkg);
        }

        try {
            JSONObject body = new JSONObject()
                    .put("p_token", token)
                    .put("p_domain", app)
                    .put("p_title", title)
                    .put("p_secs", 60)
                    .put("p_active", active);
            JSONObject r = new JSONObject(Api.call("hrms_track", body));
            if (r.optBoolean("tracking", false)) update("Tracking · checked in" + (active ? "" : " · not in use"));
            else if ("checked_out".equals(r.optString("reason"))) update("Checked out for today · nothing is recorded");
            else update("Not checked in · nothing is recorded. Check in from the FCS - SEVA app.");
        } catch (Api.ApiException ex) {
            if (ex.sessionEnded() || ex.code == 401) {
                prefs.signOut();
                update("Signed out. Open FCS - SEVA Tracker and sign in again.");
                stopSelf();
            } else {
                update("Could not reach FCS - SEVA: " + ex.getMessage());
            }
        } catch (Exception ex) {
            update("No internet. Will try again in a minute.");
        }
    }

    private String label(String pkg) {
        try {
            PackageManager pm = getPackageManager();
            return pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString();
        } catch (Exception e) {
            return pkg;
        }
    }
}

package com.chefpy.fcsseva.tracker;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.provider.Settings;
import android.text.InputType;
import android.text.format.DateUtils;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONObject;

/** Consent, sign-in and setup screens for FCS - SEVA Tracker. */
public class MainActivity extends Activity {
    static final int ORANGE = Color.rgb(234, 88, 12);
    static final int INK = Color.rgb(28, 22, 17);
    static final int MUTE = Color.rgb(110, 98, 88);

    private LinearLayout box;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final Runnable refresh = new Runnable() {
        @Override public void run() { if (new Prefs(MainActivity.this).token() != null) { render(); ui.postDelayed(this, 15000); } }
    };

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        ScrollView sv = new ScrollView(this);
        sv.setBackgroundColor(Color.rgb(255, 250, 245));
        box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        int p = dp(22);
        box.setPadding(p, dp(36), p, p);
        sv.addView(box);
        setContentView(sv);
    }

    @Override
    protected void onResume() {
        super.onResume();
        render();
        ui.removeCallbacks(refresh);
        ui.postDelayed(refresh, 15000);
    }

    @Override
    protected void onPause() { super.onPause(); ui.removeCallbacks(refresh); }

    private void render() {
        box.removeAllViews();
        header();
        Prefs prefs = new Prefs(this);
        if (!prefs.consented()) consentView(prefs);
        else if (prefs.token() == null) signInView(prefs, null);
        else statusView(prefs);
    }

    private void header() {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        ImageView logo = new ImageView(this);
        logo.setImageResource(R.mipmap.ic_launcher);
        row.addView(logo, new LinearLayout.LayoutParams(dp(52), dp(52)));
        LinearLayout t = new LinearLayout(this);
        t.setOrientation(LinearLayout.VERTICAL);
        t.setPadding(dp(14), 0, 0, 0);
        t.addView(text("FCS - SEVA", 22, INK, true));
        t.addView(text("Work-hours tracker for Android", 14, MUTE, false));
        row.addView(t);
        box.addView(row);
        View line = new View(this);
        line.setBackgroundColor(ORANGE);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(3));
        lp.setMargins(0, dp(16), 0, dp(20));
        box.addView(line, lp);
    }

    private void consentView(Prefs prefs) {
        box.addView(text("Before you start", 20, INK, true));
        gap(10);
        box.addView(text("This app helps Chefpy measure working time when you work on your phone. Only while you are checked in to FCS - SEVA, it sends once a minute:", 16, INK, false));
        gap(10);
        box.addView(bullet("Which app is open, for example WhatsApp, Phone or Chrome. Never the content: no messages, calls, photos or screens."));
        box.addView(bullet("Whether the phone is in use. Phone calls count as working, even with the screen off."));
        gap(10);
        box.addView(text("Nothing is recorded before you check in or after you check out. HR and your manager can see it, and you can see your own under Screen activity in FCS - SEVA. A notification is always shown while the tracker is on. You can stop at any time by signing out of this app.", 15, MUTE, false));
        gap(22);
        Button ok = primary("I agree and want to continue");
        ok.setOnClickListener(v -> { prefs.setConsented(); render(); });
        box.addView(ok);
        gap(10);
        Button no = secondary("Not now");
        no.setOnClickListener(v -> finish());
        box.addView(no);
    }

    private void signInView(Prefs prefs, String error) {
        box.addView(text("Sign in", 20, INK, true));
        gap(6);
        box.addView(text("Use your FCS - SEVA employee ID and password.", 15, MUTE, false));
        gap(16);
        box.addView(text("Employee ID", 14, INK, true));
        EditText id = input("E04", false);
        id.setText(prefs.empId());
        box.addView(id);
        gap(12);
        box.addView(text("Password", 14, INK, true));
        EditText pw = input("", true);
        box.addView(pw);
        TextView err = text(error == null ? "" : error, 14, Color.rgb(185, 28, 28), false);
        err.setPadding(0, dp(10), 0, 0);
        box.addView(err);
        gap(12);
        Button go = primary("Sign in");
        go.setOnClickListener(v -> {
            String uid = id.getText().toString().trim().toUpperCase();
            String pass = pw.getText().toString();
            if (uid.isEmpty() || pass.isEmpty()) { err.setText("Enter your employee ID and password."); return; }
            go.setEnabled(false);
            go.setText("Signing in…");
            new Thread(() -> {
                String msg = null;
                try {
                    JSONObject r = new JSONObject(Api.call("hrms_login", new JSONObject().put("p_id", uid).put("p_pw", pass)));
                    prefs.signIn(r.getString("token"), r.optString("id", uid), r.optString("name", uid));
                } catch (Api.ApiException ex) {
                    msg = ex.getMessage();
                } catch (Exception ex) {
                    msg = "Could not reach FCS - SEVA. Check the internet connection.";
                }
                String m = msg;
                ui.post(() -> {
                    if (m == null) { render(); maybeStart(); }
                    else { box.removeAllViews(); header(); signInView(prefs, m); }
                });
            }).start();
        });
        box.addView(go);
    }

    private void statusView(Prefs prefs) {
        box.addView(text("Signed in as " + prefs.name() + " (" + prefs.empId() + ")", 18, INK, true));
        gap(14);

        boolean usage = TrackerService.hasUsageAccess(this);
        boolean notes = Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED;
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        boolean battery = pm != null && pm.isIgnoringBatteryOptimizations(getPackageName());

        box.addView(text("Setup", 16, INK, true));
        gap(6);
        step(usage, "Usage access", "Lets the tracker see which app is open.", "Allow", v -> {
            startActivity(new Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS));
        });
        step(notes, "Notifications", "Shows that the tracker is on.", "Allow", v -> {
            if (Build.VERSION.SDK_INT >= 33) requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1);
        });
        step(battery, "Battery: unrestricted", "Stops the phone from pausing the tracker.", "Allow", v -> {
            Intent i = new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:" + getPackageName()));
            try { startActivity(i); } catch (Exception e) { startActivity(new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)); }
        });
        gap(16);

        String status;
        if (!usage) status = "Waiting for Usage access. Tap Allow above, find FCS - SEVA Tracker and switch it on.";
        else {
            maybeStart();
            String s = prefs.status();
            long at = prefs.statusAt();
            status = s.isEmpty() ? "Starting…" : s + "\nUpdated " + DateUtils.getRelativeTimeSpanString(at, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS);
        }
        TextView st = text(status, 16, INK, true);
        int pad = dp(14);
        st.setPadding(pad, pad, pad, pad);
        st.setBackground(round(Color.rgb(255, 237, 222), dp(12)));
        box.addView(st);
        gap(14);
        box.addView(text("Remember: check in from the FCS - SEVA app when you start, and check out when you finish. The tracker only records in between.", 14, MUTE, false));
        gap(18);

        Button open = primary("Open FCS - SEVA to check in");
        open.setOnClickListener(v -> startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(BuildConfig.APP_URL))));
        box.addView(open);
        gap(10);
        Button out = secondary("Sign out of tracker");
        out.setOnClickListener(v -> { TrackerService.stop(this); prefs.signOut(); render(); });
        box.addView(out);
        gap(18);
        box.addView(text("Only while checked in, once a minute: the app in use (never its content) and whether the phone is in use. Calls count as working.", 13, MUTE, false));
    }

    private void maybeStart() {
        Prefs p = new Prefs(this);
        if (p.consented() && p.token() != null && TrackerService.hasUsageAccess(this)) TrackerService.start(this);
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] perms, int[] res) { render(); }

    /* ---------- small UI helpers ---------- */
    private void step(boolean done, String title, String sub, String btn, View.OnClickListener l) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(0, dp(8), 0, dp(8));
        TextView mark = text(done ? "✓" : "•", 20, done ? Color.rgb(22, 163, 74) : ORANGE, true);
        row.addView(mark, new LinearLayout.LayoutParams(dp(30), LinearLayout.LayoutParams.WRAP_CONTENT));
        LinearLayout t = new LinearLayout(this);
        t.setOrientation(LinearLayout.VERTICAL);
        t.addView(text(title, 16, INK, true));
        t.addView(text(sub, 13, MUTE, false));
        row.addView(t, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        if (!done) {
            Button b = secondary(btn);
            b.setOnClickListener(l);
            row.addView(b, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(44)));
        }
        box.addView(row);
    }

    private TextView text(String s, int sp, int color, boolean bold) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(sp);
        t.setTextColor(color);
        t.setLineSpacing(0, 1.15f);
        if (bold) t.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        return t;
    }

    private TextView bullet(String s) {
        TextView t = text("•  " + s, 15, INK, false);
        t.setPadding(dp(6), dp(4), 0, dp(4));
        return t;
    }

    private EditText input(String hint, boolean password) {
        EditText e = new EditText(this);
        e.setHint(hint);
        e.setSingleLine(true);
        e.setTextSize(17);
        e.setTextColor(INK);
        e.setInputType(password ? (InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD)
                : (InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS));
        e.setPadding(dp(14), dp(12), dp(14), dp(12));
        GradientDrawable g = round(Color.WHITE, dp(10));
        g.setStroke(dp(1), Color.rgb(230, 214, 200));
        e.setBackground(g);
        return e;
    }

    private Button primary(String s) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        b.setTextSize(16);
        b.setTextColor(Color.WHITE);
        b.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        b.setBackground(round(ORANGE, dp(12)));
        b.setMinHeight(dp(52));
        return b;
    }

    private Button secondary(String s) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        b.setTextSize(15);
        b.setTextColor(INK);
        GradientDrawable g = round(Color.WHITE, dp(12));
        g.setStroke(dp(1), Color.rgb(230, 214, 200));
        b.setBackground(g);
        b.setPadding(dp(16), 0, dp(16), 0);
        return b;
    }

    private GradientDrawable round(int color, int r) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(color);
        g.setCornerRadius(r);
        return g;
    }

    private void gap(int d) {
        View v = new View(this);
        box.addView(v, new LinearLayout.LayoutParams(1, dp(d)));
    }

    private int dp(int v) { return Math.round(v * getResources().getDisplayMetrics().density); }
}

package com.chefpy.fcsseva.tracker;

import android.content.Context;
import android.content.SharedPreferences;

/** Small wrapper around the app's saved settings. */
final class Prefs {
    private final SharedPreferences p;

    Prefs(Context c) { p = c.getSharedPreferences("tracker", Context.MODE_PRIVATE); }

    boolean consented() { return p.getBoolean("consent", false); }
    void setConsented() { p.edit().putBoolean("consent", true).apply(); }

    String token() { return p.getString("token", null); }
    String empId() { return p.getString("emp", ""); }
    String name() { return p.getString("name", ""); }
    void signIn(String token, String emp, String name) {
        p.edit().putString("token", token).putString("emp", emp).putString("name", name).apply();
    }
    void signOut() { p.edit().remove("token").remove("emp").remove("name").remove("status").remove("statusAt").apply(); }

    String status() { return p.getString("status", ""); }
    long statusAt() { return p.getLong("statusAt", 0); }
    void setStatus(String s) { p.edit().putString("status", s).putLong("statusAt", System.currentTimeMillis()).apply(); }
}

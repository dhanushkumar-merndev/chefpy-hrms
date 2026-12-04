# FCS - SEVA Tracker for Android

Records, once a minute and only while the employee is checked in to FCS - SEVA, which app is open (never its content) and whether the phone is in use. Phone calls count as working. Uses the same `hrms_track` database function as the laptop extension.

The APK is built by GitHub Actions on every change in `android/` and attached to a GitHub release (`tracker-android-1.0.N`).

## Signing key (do this once, before rolling out)

Android only installs an update if it is signed with the same key as the installed app. Add these repository secrets (Settings → Secrets and variables → Actions):

- `ANDROID_KEYSTORE_B64`: the keystore file, base64-encoded
- `ANDROID_KEYSTORE_PASSWORD`: its password
- `ANDROID_KEY_ALIAS`: the key alias

Create a keystore with:

```
keytool -genkeypair -keystore fcs-seva-tracker.jks -alias fcsseva -keyalg RSA -keysize 2048 -validity 10000
base64 -w0 fcs-seva-tracker.jks   # paste the output into ANDROID_KEYSTORE_B64
```

Keep the .jks file and password safe; without them you cannot ship updates to installed phones. Builds made without these secrets use a temporary test key.

## Install on a phone

1. Download `fcs-seva-tracker.apk` from the latest release and open it. Allow "Install unknown apps" for the browser or Files app when asked.
2. Open FCS - SEVA Tracker, read and accept the consent screen, and sign in with the employee ID and password.
3. Tap Allow for Usage access (switch on FCS - SEVA Tracker), Notifications, and Battery: unrestricted.
4. The notification "FCS - SEVA Tracker is on" stays while it runs. It records only while the person is checked in.

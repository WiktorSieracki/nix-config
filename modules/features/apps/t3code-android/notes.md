# t3code-android notes

## 2026-11-03: connecting a phone over wireless debugging

The Device panel lists any phone `adb devices -l` shows, next to emulators. Only
the first connection needs the phone in hand:

1. On the phone: Developer options → Wireless debugging → Pair device with
   pairing code.
2. `adb pair <ip>:<pairing-port> <code>`. The pairing port is not the connect
   port shown at the top of the Wireless debugging screen.
3. `adb connect <ip>:<connect-port>`, or wait for mDNS to do it.

The key lands in `~/.android/adbkey`, so it survives rebuilds. The phone must be
on the same LAN.

## 2026-11-03: the SDK must look complete to T3 Code

`LocalDeviceHost.ts` refuses Android outright without `emulator` and
`cmdline-tools/latest/bin/avdmanager`, although a physical phone never uses the
emulator. That is the reason for the ~2 GB closure (emulator 846 MB, JDK 473 MB).
No system images are installed, so no emulator can boot from this SDK.

## 2026-12-25: the JDK under sdkmanager and avdmanager

nixpkgs' androidenv wraps `sdkmanager` and `avdmanager` with `pkgs.jdk17`, the
full JDK. On the desktop that was 474 MiB unshared, and its only referrer was
the SDK. It is replaced by `jre17_minimal` (a jlink image) with the modules the
tools load, which is 88 MiB. The SDK closure goes from 2038.5 to 1652.5 MiB
(projected from the store graph, not switched). The JRE is a new path, so the
disk gain shows only after the old JDK is garbage-collected.

- `java.desktop` must stay. Without it `sdkmanager` dies with
  `NoClassDefFoundError: java/awt/Image`: its JAXB binding refers to AWT classes.
  The module brings GTK and CUPS only as RUNPATH entries; those are already in
  the system closure.
- Nothing on the user's PATH came from this JDK. The SDK's `bin` holds only
  `adb`, so Gradle still gets `javac` from the `java` feature.
- Checked with a private HOME and ANDROID_USER_HOME: `sdkmanager --version`,
  `--list_installed`, `avdmanager list avd|device|target`, `adb version`,
  `emulator -list-avds` give the same output as before.

The SDK is now 1223 MiB unshared, JRE included. Most of it is the emulator
(875 MiB), which is needed only as a presence check and cannot boot without a
system image. It stays because removing it means a stub. `cmake` (74 MiB) stays
too: Gradle's `externalNativeBuild` uses it for native code.

# Oxide Browser R8/ProGuard rules.
#
# OX-237: the old blanket keeps (-keep org.oxide.browser.** and io.flutter.**)
# retained every app/Flutter class unobfuscated and defeated minification.
# Manifest entry points are kept by the rules aapt generates from the
# manifest, and Flutter/GeckoView/tor-android/AndroidX ship consumer rules for
# what their JNI/reflection needs. Only the manifest component class names are
# pinned explicitly below as belt-and-braces; their members may still shrink.
# Validate with a minified release build + Gecko/Tor smoke test before shipping.
-keep class org.oxide.browser.MainActivity { <init>(); }
-keep class org.oxide.browser.BootLogActivity { <init>(); }
-keep class org.oxide.browser.NewPrivateTabTileService { <init>(); }
-keep class org.oxide.browser.OxideWidgetProvider { <init>(); }
-keep class org.oxide.browser.PlaybackService { <init>(); }
-keep class org.oxide.browser.BurnTaskService { <init>(); }
-keep class org.oxide.browser.BurnForegroundService { <init>(); }

# Keep generic signatures / annotations that libraries may read reflectively.
-keepattributes Signature, InnerClasses, EnclosingMethod, *Annotation*

# adblock-rust JNI surface: the Rust cdylib resolves these exact names.
-keep class org.oxide.browser.AdblockRust {
    native <methods>;
}
# WorkManager instantiates the worker by class name from its database;
# the name must survive R8 and app updates.
-keep class org.oxide.browser.FilterUpdateWorker { <init>(android.content.Context, androidx.work.WorkerParameters); }

# R8 release crash 2026-12-22: WorkManager Room DB creation failed
# (WorkDatabase.canonicalName) - Room/WorkManager reflection needs keeps.
-keep class androidx.work.impl.** { *; }
-keep class androidx.work.** { *; }
-keep class androidx.room.** { *; }
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class **_Impl { *; }
-keep class androidx.startup.** { *; }
-keep class * extends androidx.work.ListenableWorker { <init>(android.content.Context, androidx.work.WorkerParameters); }

# Tor crash 2026-12-22 (release only): tor-android ships NO consumer rules.
# libtor.so JNI looks up TorService's private fields by name
# (GetFieldID "torConfiguration" J / "torControlFd" I); R8 removed both as
# unused from Java, so createTorConfiguration/mainConfigurationFree threw
# NoSuchFieldError on the tor thread and killed the process. The default
# native-method keep does not cover fields. Keep the whole JNI surface.
-keep class org.torproject.jni.TorService {
    native <methods>;
    private long torConfiguration;
    private int torControlFd;
    private static java.io.FileDescriptor prepareFileDescriptor(java.lang.String);
}
-keep class org.torproject.jni.** { *; }
-keep class net.freehaven.tor.control.** { *; }

# ML Kit barcode (mobile_scanner) 2026-12-22: ML Kit instantiates its
# components reflectively (MlKitComponentDiscovery / @KeepForSdk); R8 stripped
# reflective constructors in release (usage.txt), likely breaking QR scan.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_** { *; }
-keep class com.google.android.gms.internal.mlkit_common.** { *; }
-keep class * extends com.google.mlkit.common.sdkinternal.MlKitComponentDiscovery { *; }
-dontwarn com.google.mlkit.**

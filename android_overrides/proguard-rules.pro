# ML Kit finds its components through "registrar" classes that it creates by
# reflection (manifest meta-data -> Class.forName -> no-argument constructor).
#
# AGP 9 runs R8 with android.r8.strictFullModeForKeepRules, under which the
# rule shipped by firebase-components ("-keep class * implements
# ...ComponentRegistrar") keeps the class but no longer its constructor. In a
# release build every registrar then fails to instantiate, the translation,
# language-ID and OCR plugins throw while registering, and Dart sees
# MissingPluginException. Debug builds do not run R8, so they are unaffected.
#
# tool/verify_apk.py checks the built APK for exactly this.
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    <init>();
}

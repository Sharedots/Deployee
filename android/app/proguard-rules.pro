# R8 rules for the release build.
#
# Almost nothing here is app code: the Dart half is compiled ahead of time and
# R8 never sees it. What is left is the Flutter embedding plus the Java and
# Kotlin halves of a handful of plugins, and the rules below keep the parts of
# those that are reached by reflection or from native code.

# Flutter embedding, reached from libflutter.so by name.
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**

# The method channel target, runtime supervisor, and foreground service.
-keep class com.deployee.app.MainActivity { *; }
-keep class com.deployee.app.HostRuntime { *; }
-keep class com.deployee.app.HostRuntime$* { *; }
-keep class com.deployee.app.VmRuntime { *; }
-keep class com.deployee.app.VmRuntime$* { *; }
-keep class com.deployee.app.Credentials { *; }
-keep class com.deployee.app.ServerForegroundService { *; }

# path_provider reaches Android through JNI rather than a plugin class, and
# native code resolves these by name. Renaming any of them would break the
# lookup that finds the app's storage directory, which is the first thing the
# app does on launch.
-keep class com.github.dart_lang.jni.** { *; }
-keep class com.github.dart_lang.jni_flutter.** { *; }

# Plugin entry points. GeneratedPluginRegistrant names each of these, so R8
# already keeps them, but the registrant itself is generated and gitignored and
# these are cheap insurance if it is ever absent at shrink time.
-keep class com.mr.flutter.plugin.filepicker.** { *; }
-keep class io.flutter.plugins.pathprovider.** { *; }
-keep class io.flutter.plugins.sharedpreferences.** { *; }
-keep class io.flutter.plugins.urllauncher.** { *; }

# file_picker reaches the Play Core split-install classes only on app bundles
# that ship deferred components. This build does not, so the references are
# unresolved and harmless.
-dontwarn com.google.android.play.core.**

# Line numbers make a stack trace from a released build worth reading, and
# renaming the file attribute keeps the original source names out of it.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

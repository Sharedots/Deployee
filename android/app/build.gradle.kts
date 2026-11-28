// Derived from HttpServe (Apache-2.0). Modified for DePloyee.
plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Workaround for a Flutter Gradle plugin bug that breaks builds when the
// project path contains a space.
//
// `flutter assemble` writes flutter_build.d in Makefile syntax, escaping a
// space as a single backslash ("...\Surya\ PC\..."). FlutterTaskHelper's
// readDependencies then tries to undo it with `replace("\\\\ ", " ")`, which in
// Kotlin source is *two* backslashes plus a space, so it never matches. The
// escape survives into the task's declared outputs and Gradle fails with:
//   Failed to create parent directory 'C:\Users\Surya\ PC\OneDrive\Desktop\HTTP'
//
// The parse only happens when a dep file from an earlier run exists, so
// removing it during configuration - before Gradle snapshots task inputs and
// outputs - sidesteps the bug entirely. `flutter assemble` keeps its own
// incremental state, so the only cost is Gradle's up-to-date check for this one
// task. Machines whose path has no spaces are left untouched.
if (projectDir.absolutePath.contains(" ")) {
    val flutterIntermediates = layout.buildDirectory
        .dir("intermediates/flutter")
        .get()
        .asFile

    if (flutterIntermediates.isDirectory) {
        flutterIntermediates.walkTopDown()
            .filter { it.isFile && it.name == "flutter_build.d" }
            .forEach { it.delete() }
    }
}

android {
    namespace = "com.deployee.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "com.deployee.app"
        // file_picker requires 21+; the foreground service paths are version-guarded.
        minSdk = maxOf(flutter.minSdkVersion, 23)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val releaseKeystore = providers.environmentVariable("DEPLOYEE_KEYSTORE").orNull
    if (releaseKeystore != null) {
        signingConfigs.create("production") {
            storeFile = file(releaseKeystore)
            storePassword = providers.environmentVariable("DEPLOYEE_KEYSTORE_PASSWORD").get()
            keyAlias = providers.environmentVariable("DEPLOYEE_KEY_ALIAS").get()
            keyPassword = providers.environmentVariable("DEPLOYEE_KEY_PASSWORD").get()
        }
    }
    buildTypes {
        release {
            if (releaseKeystore != null) {
                signingConfig = signingConfigs.getByName("production")
            }

            // R8 has almost no app code to work on, since the Dart half is
            // compiled ahead of time, but it still strips the unused parts of
            // the embedding and the plugins and renames what is left.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    // Reproducible enough to compare two builds of the same commit.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }
}

dependencies {
    // NotificationCompat / foreground service helpers used by ServerForegroundService
    implementation("androidx.core:core-ktx:1.13.1")
}

flutter {
    source = "../.."
}

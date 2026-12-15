// Release signing (R-027, D-014): the release APK is signed with the
// ONE release keystore, created once on 2026-12-10. Its file and
// passwords live ONLY in GitHub Actions secrets (ANDROID_KEYSTORE_BASE64,
// ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD);
// the CI workflow restores them into key.properties before building.
// Never commit the keystore or key.properties, and never change the
// key or the package name (com.paradise.paradise): Android refuses to
// install an update signed with a different key or package.
//
// F-12: a release build FAILS without the key. There is deliberately
// no silent fallback to debug signing any more: a debug-signed APK
// that looks like a release artifact cannot upgrade-install over the
// properly signed one, so producing one by accident was worse than
// failing loudly. The check runs at configuration time, but only
// when a release assemble/bundle task was actually requested, so
// debug builds, `flutter test`, `flutter analyze`, and IDE sync keep
// working without the key.
//
// Local release-mode testing, two explicit ways (both clearly
// debug-signed and never to be published):
//   1. Direct Gradle: ./gradlew assembleInternal — the `internal`
//      build type below is release-shaped (not debuggable) but
//      always debug-signed. Its name says what it is.
//   2. Flutter CLI: `flutter run --release` / `flutter build apk
//      --release` with `allowDebugSigning=true` in your user-level
//      ~/.gradle/gradle.properties (never commit it, and never put
//      it in this project's gradle.properties). The build prints a
//      loud warning when this opt-in is active. The Flutter CLI
//      cannot select a custom build type, which is why the property
//      opt-in exists alongside the `internal` build type.

import java.util.Properties

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(keystorePropertiesFile.inputStream())
}

// Explicit opt-in for local release-mode testing only (see the header
// comment). Set it in ~/.gradle/gradle.properties, or pass
// -PallowDebugSigning=true to a direct ./gradlew invocation. CI never
// sets it, so a release build without the keystore always fails there.
val allowDebugSigning = (project.findProperty("allowDebugSigning") as String?) == "true"

// The opt-in must never be committed (audit Low, batch 11):
// findProperty also reads the PROJECT gradle.properties, so a
// committed allowDebugSigning=true there would silently
// debug-sign every release. Fail configuration if either
// project properties file mentions it; the user-level
// ~/.gradle/gradle.properties and -P flag stay available.
for (propsFile in listOf(
    rootProject.file("gradle.properties"),
    file("gradle.properties")
)) {
    if (propsFile.exists() &&
        propsFile.readText().contains("allowDebugSigning")
    ) {
        throw GradleException(
            "allowDebugSigning must never be committed in " +
                propsFile.path + " (audit Low, batch 11). Set it " +
                "in ~/.gradle/gradle.properties or pass " +
                "-PallowDebugSigning=true for local testing only."
        )
    }
}

// (Lambda, not a fun, so it captures the script scope reliably
// under the Kotlin DSL.)
val keystoreProperty = { name: String ->
    (keystoreProperties[name] as String?)?.takeIf { it.isNotBlank() }
}

// Fail fast, at configuration time, when a real release build is
// requested without the release key and without the explicit local
// opt-in. Only the requested tasks are inspected, so configuring the
// project for any other purpose (debug builds, tests, IDE sync) is
// unaffected. This covers the normal paths (`flutter build apk
// --release`, `flutter run --release`, `./gradlew assembleRelease`
// / `bundleRelease`). Kept as a lambda (not a fun) so it captures the
// script's project scope reliably under the Kotlin DSL.
val checkReleaseSigningConfig = {
    if (!keystorePropertiesFile.exists()) {
        if (!allowDebugSigning) {
            throw GradleException(
                "Release signing key not configured: android/key.properties is missing. " +
                    "The release build refuses to fall back to debug signing (F-12), because a " +
                    "debug-signed APK cannot upgrade-install over the properly signed release. " +
                    "In CI the keystore is restored from GitHub Actions secrets before building. " +
                    "For local release-mode testing only, use the `internal` build type " +
                    "(./gradlew assembleInternal) or set allowDebugSigning=true in " +
                    "~/.gradle/gradle.properties."
            )
        }
        logger.warn(
            "WARNING: building the release variant with the DEBUG signing key " +
                "(allowDebugSigning=true). This APK must never be published: it cannot " +
                "upgrade-install over the properly signed release."
        )
    } else {
        val missing = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
            .filter { keystoreProperty(it) == null }
        if (missing.isNotEmpty()) {
            throw GradleException(
                "android/key.properties is missing required entries: ${missing.joinToString(", ")}. " +
                    "The release build cannot be signed with an incomplete key configuration."
            )
        }
    }
}
val releaseTaskRequested = gradle.startParameter.taskNames.any { taskName ->
    taskName.contains("Release") &&
        (taskName.startsWith("assemble") || taskName.startsWith("bundle"))
}
if (releaseTaskRequested) {
    checkReleaseSigningConfig()
}
// Backstop for indirect invocations (e.g. `./gradlew build`, which
// runs the release packaging without naming a release task): refuse
// to package/sign the release variant without the key, before any
// signing happens. The `internal` build type is intentionally
// debug-signed, so its packaging tasks are not guarded.
tasks.configureEach {
    if (name == "packageRelease" || name == "packageReleaseBundle") {
        doFirst { checkReleaseSigningConfig() }
    }
}

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.paradise.paradise"
    // compileSdk 37, one level above the Flutter default (36):
    // permission_handler 13.x (R-327 deep update) compiles against
    // API 37 — Gradle refuses to build with a lower compileSdk.
    // compileSdk only affects which APIs are visible at compile
    // time; minSdk/targetSdk (the install and runtime behavior,
    // R-027) stay on the Flutter defaults.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    lint {
        // lintVital crashes inside the image_picker_android
        // plugin on the ubuntu-24.04 runner JDK
        // (NoSuchMethodError in lint's JavaDocParser while
        // analysing ExifDataCopier.java; CI + release runs
        // 2026-12-15). It is a lint/toolchain bug, not an app
        // finding, and it blocks every release-shaped build.
        // Fatal-lint-on-release is therefore off; the merged
        // manifest audit in CI and the APK verification step
        // in the release workflow remain the release gates.
        // Revisit when AGP/Kotlin or the runner JDK moves.
        checkReleaseBuilds = false
    }

    defaultConfig {
        // The Application ID is the Android package name
        // (com.paradise.paradise, R-027): never change it, or
        // updates over the installed app stop working.
        applicationId = "com.paradise.paradise"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Pinned explicitly (audit Low, batch 11): these were
        // flutter.minSdkVersion/targetSdkVersion, invisible in
        // repo text, so a Flutter bump would silently change
        // the install floor and runtime behaviour. Values are
        // the Flutter 3.50 defaults the app already shipped
        // with; raising either is a deliberate, reviewed edit.
        minSdk = 24
        targetSdk = 36
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            // PKCS12 keystore (created with openssl; no JDK on the build VM).
            storeType = "PKCS12"
            keyAlias = keystoreProperty("keyAlias")
            keyPassword = keystoreProperty("keyPassword")
            storeFile = keystoreProperty("storeFile")?.let { file(it) }
            storePassword = keystoreProperty("storePassword")
        }
    }

    buildTypes {
        release {
            // Release signing ONLY when key.properties exists (CI and
            // local release builds with the key). Without it the
            // configuration-time guard above has already failed the
            // build — unless allowDebugSigning was explicitly opted
            // into, in which case debug signing is used with a loud
            // warning. There is no silent fallback any more (F-12).
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // Minify/shrink decision (audit Low, batch 11):
            // deliberately OFF, explicitly. Flutter release is
            // already AOT-compiled and tree-shaken; R8 resource/
            // code shrinking risks breaking plugin reflection
            // (notifications, secure storage, local_auth) in
            // ways only a real phone would reveal, for a size
            // saving the owner never asked for. Dart
            // --obfuscate is likewise not used: it would make
            // owner-reported stack traces unreadable. Revisit
            // only with a device-tested release candidate.
            isMinifyEnabled = false
            isShrinkResources = false
        }
        create("internal") {
            // Local release-mode testing only (F-12): release-shaped
            // (not debuggable) but ALWAYS debug-signed. Never publish
            // this: it cannot upgrade-install over the properly
            // signed release. Build it directly with
            // ./gradlew assembleInternal — the Flutter CLI cannot
            // select a custom build type.
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            isDebuggable = false
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// JVM unit tests for the pure Kotlin logic (R-357): JUnit 4,
// run in CI with ./gradlew testDebugUnitTest. No Android
// runtime or emulator is involved.
dependencies {
    testImplementation("junit:junit:4.13.2")
}

import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

// Signing: reads android/key.properties when present (gitignored, created
// by CI from secrets or locally by Ahmed). No key has been generated yet;
// without it, release builds fall back to debug signing and must not be
// delivered as a signed release.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "dev.ahmed.shaghal"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // Core library desugaring for plugin compatibility.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // applicationId proposed by Muse; Ahmed to confirm before official release.
        applicationId = "dev.ahmed.shaghal"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Split APKs, one file per architecture (Ahmed, 2026-12-24):
        // build with `flutter build apk --split-per-abi`. That flag is
        // the single ABI mechanism — do NOT add ndk.abiFilters or
        // packaging jniLibs excludes here, they would defeat splitting.
        // Each output APK must contain only its own ABI under lib/
        // (verified from the final files, locally and in CI).
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    // Release lint-vital disabled: AGP 9.3.1 lint analyzer crashes on
    // webview_flutter_android (known incident, apk-build-errors.md
    // 2026-12-27). flutter analyze + tests remain the CI gate.
    lint {
        checkReleaseBuilds = false
    }

    packaging {
        resources {
            excludes += listOf(
                "/META-INF/{AL2.0,LGPL2.1}",
            )
        }
    }
}

flutter {
    source = "../.."
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // SAF folder import (DocumentFile tree walk) in MainActivity.
    implementation("androidx.documentfile:documentfile:1.0.1")
}

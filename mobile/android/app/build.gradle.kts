plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Firebase (push FCM): plugin google-services membaca
// android/app/google-services.json menjadi resource Android saat build.
// Diterapkan hanya bila file itu ada — tanpa file, plugin ini membuat
// build gagal, padahal aplikasi sengaja tetap jalan tanpa Firebase
// (push berstatus "belum dikonfigurasi"). Jadi mengaktifkan push cukup
// meletakkan google-services.json di folder ini lalu build ulang,
// tanpa mengedit Gradle lagi. File itu tidak ikut Git/ZIP.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
} else {
    println(
        "CATATAN: android/app/google-services.json tidak ditemukan; " +
            "push Firebase tidak aktif (aplikasi tetap jalan). " +
            "Lihat bagian Notifikasi push di README."
    )
}

android {
    namespace = "com.baguspanji.monvps"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // 1. Enable core library desugaring
        isCoreLibraryDesugaringEnabled = true

        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.baguspanji.monvps"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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

dependencies {
    // 2. Add the desugaring library dependency
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

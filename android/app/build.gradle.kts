plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.ordermeja.pos.ordermeja"
    compileSdk = 37
    ndkVersion = "30.0.16248370"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.ordermeja.pos"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = 34
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }


    // ORDERMEJA-FLAVOR
    // AGP 8+ mematikan resValue secara default; wajib dinyalakan untuk app_name.
    buildFeatures {
        resValues = true
    }

    flavorDimensions += "role"
    productFlavors {
        create("kasir") {
            dimension = "role"
            applicationIdSuffix = ".kasir"
            resValue("string", "app_name", "OrderMeja Kasir")
        }
        create("pelanggan") {
            dimension = "role"
            applicationIdSuffix = ".pelanggan"
            resValue("string", "app_name", "OrderMeja")
        }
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

// ORDERMEJA-FLAVOR: plugin google-services hanya untuk build kasir, dan hanya bila
// google-services.json ada, sehingga pelanggan (atau kasir tanpa Firebase)
// tetap bisa build.
val isKasirBuild = gradle.startParameter.taskNames.any { it.contains("kasir", ignoreCase = true) }
if (isKasirBuild && file("src/kasir/google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

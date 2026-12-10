import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Teszt változat: `--dart-define-from-file=config/teszt.json` (APP_ENV=teszt) → külön app
// (hu.flottafuvar.sofor.teszt, „Flotta Teszt”), az éles mellé telepíthető. A dart-define-okat a Flutter
// base64-ben adja át a `dart-defines` Gradle-tulajdonságban.
val dartDefines = (project.findProperty("dart-defines") as String?).orEmpty()
    .split(",").filter { it.isNotBlank() }.map { String(Base64.getDecoder().decode(it)) }
val isTeszt = "APP_ENV=teszt" in dartDefines

android {
    namespace = "hu.flottafuvar.sofor"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // A flutter_local_notifications a Java 8+ API-kat régebbi Androidon is használja.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // A végleges alkalmazásazonosító; a Firebase-ben is ezzel van regisztrálva.
        applicationId = "hu.flottafuvar.sofor"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Az app saját kamerája (camera / CameraX) legalább Android 7.0-t (API 24) kér.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        if (isTeszt) applicationIdSuffix = ".teszt"
        manifestPlaceholders["appLabel"] = if (isTeszt) "FF Sofőr Teszt" else "FF Sofőr"
        // A teszt app ikonján piros „TESZT” csík (az élesé változatlan).
        manifestPlaceholders["appIcon"] = if (isTeszt) "@mipmap/ic_launcher_teszt" else "@mipmap/ic_launcher"
    }

    // Release key: android/key.properties (the CI/CD writes it from secrets; never committed).
    // Without it the release build is signed with the debug key, as before.
    val keyProperties = Properties().apply {
        val file = rootProject.file("key.properties")
        if (file.exists()) file.inputStream().use { load(it) }
    }
    signingConfigs {
        if (keyProperties.getProperty("storeFile") != null) {
            create("release") {
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

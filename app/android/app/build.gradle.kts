import java.util.Properties
import org.gradle.api.tasks.Sync

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val microphoneAssets = layout.buildDirectory.dir("generated/microphoneAssets")
val stageMicrophoneAssets by tasks.registering(Sync::class) {
    from("../../assets/mic_models") { include("*.tflite", "*.onnx", "*.f32") }
    into(microphoneAssets.map { it.dir("mic_models") })
}
tasks.named("preBuild") { dependsOn(stageMicrophoneAssets) }
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(keystorePropertiesFile.inputStream())
}

android {
    namespace = "com.hypnopitch.app"
    compileSdk = 36
    ndkVersion = "27.0.12077973"
    assetPacks += setOf(":samples_pack")

    externalNativeBuild {
        cmake {
            path = file("../../native/CMakeLists.txt")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    // Define flavor dimensions
    flavorDimensions.add("environment")

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.hypnopitch.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        minSdk = 26

        externalNativeBuild {
            cmake {
                arguments += listOf("-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON")
            }
        }
        
        ndk {
            abiFilters.addAll(listOf("arm64-v8a", "x86_64"))
        }
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile")!!)
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                if (keystorePropertiesFile.exists()) {
                    signingConfigs.getByName("release")
                } else {
                    signingConfigs.getByName("debug")
                }
        }
    }

    productFlavors {
        create("prod") {
            dimension = "environment"
            manifestPlaceholders["appHost"] = "4tnd.link"
        }
        create("stage") {
            dimension = "environment"
            manifestPlaceholders["appHost"] = "devtest.4tnd.link"
        }
    }

    sourceSets {
        getByName("main") {
            assets.srcDir(microphoneAssets)
            jniLibs.srcDir("../../native/sunvox_lib/sunvox_lib/android/sample_project/SunVoxLib/src/main/jniLibs")
        }
    }
}

dependencies {
    implementation("com.google.android.play:asset-delivery:2.2.2")
}

flutter {
    source = "../.."
}

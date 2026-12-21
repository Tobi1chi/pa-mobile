plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.paopen.pa_mobile"
    // flutter_local_notifications 23 and androidx.core 1.19 need API 37 to compile against.
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications needs core library desugaring.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.paopen.pa_mobile"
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

    buildFeatures { buildConfig = true }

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

// The mobile repo and pa-remote share the same locked Iroh core.
val irohRoot = file(System.getenv("PA_IROH_SOURCE") ?: "../../../DSH-OpenPA/modules/pa-remote/iroh")
val irohAbis = System.getenv("PA_IROH_ABIS") ?: "arm64-v8a x86_64 armeabi-v7a"
for (mode in listOf("debug", "profile", "release")) {
    val variant = mode.replaceFirstChar { it.uppercase() }
    val output = layout.buildDirectory.dir("iroh/$mode").get().asFile
    android.sourceSets.maybeCreate(mode).jniLibs.srcDir(output)
    val ndk = android.ndkDirectory
    val nativeHub = tasks.register<Exec>("build${variant}Iroh") {
        val script = file("../../tool/build_iroh_android.sh")
        inputs.files(script, irohRoot.resolve("Cargo.toml"), irohRoot.resolve("Cargo.lock"), irohRoot.resolve("rust-toolchain.toml"))
        inputs.dir(irohRoot.resolve("src"))
        inputs.property("abis", irohAbis)
        inputs.property("ndk", ndk.path)
        outputs.dir(output)
        commandLine("bash", script, irohRoot, output, ndk, irohAbis, mode)
    }
    tasks.matching { it.name == "pre${variant}Build" }.configureEach { dependsOn(nativeHub) }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("io.github.webrtc-sdk:android:150.7871.09")
    implementation(project(":sense-runtime"))
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.bouncycastle:bcprov-jdk18on:1.79")
    implementation("androidx.work:work-runtime:2.10.5")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("com.google.android.gms:play-services-auth-api-phone:18.3.0")
    implementation("com.google.android.gms:play-services-location:21.3.0")
}

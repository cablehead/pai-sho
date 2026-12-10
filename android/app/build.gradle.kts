plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "stream.cross.paisho"
    compileSdk = 35

    defaultConfig {
        applicationId = "stream.cross.paisho"
        minSdk = 29
        targetSdk = 35
        versionCode = 12
        versionName = "0.12"
        ndk { abiFilters += "arm64-v8a" }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // Signed with the debug key until there is a release key, so the
            // APK installs by hand.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    // Probe: a JavaScript engine that runs on Android, interpreted, and a
    // way past Android's block on hidden APIs.
    implementation("org.mozilla:rhino:1.7.15")
    implementation("org.lsposed.hiddenapibypass:hiddenapibypass:6.1")
}

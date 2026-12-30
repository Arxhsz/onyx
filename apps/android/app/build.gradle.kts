plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "app.onyx.client"
    compileSdk = 36
    defaultConfig {
        applicationId = "app.onyx.client"
        minSdk = 29
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    // Your own key from outside the project, when there is one; otherwise the debug key, which is fine for installing it yourself.
    val key = System.getenv("ONYX_KEYSTORE")
    if (key != null) signingConfigs.create("own") {
        storeFile = file(key)
        storePassword = System.getenv("ONYX_KEYSTORE_PASSWORD")
        keyAlias = System.getenv("ONYX_KEY_ALIAS")
        keyPassword = System.getenv("ONYX_KEYSTORE_PASSWORD")
    }
    buildTypes.getByName("release") {
        isMinifyEnabled = false
        signingConfig = signingConfigs.getByName(if (key != null) "own" else "debug")
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
}
kotlin { jvmToolchain(17) }

dependencies {
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}

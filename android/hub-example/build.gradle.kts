plugins { id("com.android.application") }
android {
    namespace = "dev.paopen.example"
    compileSdk = 37
    defaultConfig {
        applicationId = "dev.paopen.example"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = "1"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
dependencies { implementation(project(":hub-sdk")) }

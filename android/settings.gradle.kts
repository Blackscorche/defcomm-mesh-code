pluginManagement {
    // The SDK installation is read-only in this remote workspace. Gradle needs a
    // writable project cache for included builds, so use a local mirror instead.
    includeBuild("flutter-gradle-plugin-cache")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "8.9.2" apply false
    id("org.jetbrains.kotlin.android") version "2.1.20" apply false
}

rootProject.name = "off_grid_mesh_android"
include(":app")

// DshMobile Android — 根构建脚本（M0）
// 版本锁定：Gradle 8.10.2 / AGP 8.7.3 / Kotlin 2.0.21 / Compose BOM 2024.10.01，
// 全部版本进 gradle/libs.versions.toml（版本目录）并 pin。
plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.kotlin.android) apply false
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.kotlin.compose) apply false
}

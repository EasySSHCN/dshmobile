// DshMobile Android — :core（纯 Kotlin/JVM 模块，协议 v1 加密基础 + 向量 harness）
// 不依赖 Android SDK / Android Keystore；Keystore 包裹放 :app（M1）。
plugins {
    alias(libs.plugins.kotlin.jvm)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    // X25519 / HKDF-SHA256 / HMAC-SHA256 / SHA-256 使用 BouncyCastle 1.80.2（设计项/设计项 批准）。
    implementation(libs.bouncycastle.bcprov)
    testImplementation(libs.junit)
}

tasks.test {
    useJUnit()
    // 向量文件只读复用 protocol 包（单一事实来源，不复制）：
    //   DshMobile/apps/android/core -> ../../../packages/protocol/vectors/v1.json
    val defaultVectorsDir = layout.projectDirectory.dir("../../../packages/protocol/vectors")
    val vectorsDir = providers.gradleProperty("dshmobile.vectorsDir")
        .getOrElse(defaultVectorsDir.asFile.absolutePath)
    systemProperty("dshmobile.vectors.dir", vectorsDir)
    // 便于在测试报告中核对向量目录（不打印任何私钥/密钥材料）。
    doFirst {
        logger.lifecycle("dshmobile.vectors.dir=$vectorsDir")
    }
    testLogging {
        events("passed", "failed", "skipped")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}

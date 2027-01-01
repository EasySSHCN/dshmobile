// Android 客户端 — :app（Compose 最小壳 + M1b 基础设施：Keystore 包裹/OkHttp 中继/配对编排/
// CameraX+ZXing 扫码/剪贴板/DataStore 设置/TTS 封装；M2 在其上做页面与 UI/文案对齐；
// M4 新增 OTA：Ed25519 清单验签（BouncyCastle 1.80.2 已批准依赖）/下载/APK 校验/FileProvider 系统安装器）
// 版本/包名依据 与 项目组裁定（M2）：applicationId=com.dshmobile.app；versionName 0.3.0、versionCode 8
// （vc7：新增 DSHPlug 对接——匿名使用统计 opt-in 开关/接口基地址可配置/24h 去抖 + 用户反馈表单/附件上传/回执查询）
// （r20：多关键词 AND 搜索 + 下载页按项目分目录；0.3.0 基线含未读+提示音+紧凑化+搜索行、保活二期+OTA 自动安装）；minSdk=28；targetSdk=compileSdk=35。
// 正式 release 签名只从受控环境变量读取（不入库/不打印口令），缺失时 release 构建失败关闭；
// debug 签名保持不变。
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

// ---- 受控 release 签名（fail-closed）：环境变量 DSHMOBILE_RELEASE_{STORE_FILE,STORE_PASSWORD,KEY_ALIAS,KEY_PASSWORD} ----
val releaseSigningEnvNames = listOf(
    "DSHMOBILE_RELEASE_STORE_FILE",
    "DSHMOBILE_RELEASE_STORE_PASSWORD",
    "DSHMOBILE_RELEASE_KEY_ALIAS",
    "DSHMOBILE_RELEASE_KEY_PASSWORD",
)
val releaseSigningEnv = releaseSigningEnvNames.associateWith { providers.environmentVariable(it).orNull?.takeIf { v -> v.isNotBlank() } }
val releaseTaskRequested = gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }
if (releaseTaskRequested) {
    val missing = releaseSigningEnv.filterValues { it == null }.keys
    if (missing.isNotEmpty()) {
        throw GradleException("Release signing environment missing: ${missing.joinToString(", ")} (fail-closed)")
    }
    if (!file(releaseSigningEnv.getValue("DSHMOBILE_RELEASE_STORE_FILE")!!).isFile) {
        throw GradleException("Release signing store file not found (DSHMOBILE_RELEASE_STORE_FILE)")
    }
}

android {
    namespace = "com.dshmobile.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.dshmobile.app"
        minSdk = 28
        targetSdk = 35
        // 0.4.4 消息来源标记：vc18/0.4.3 → vc19/0.4.4（双端同批）；0.4.5 转版：vc19/0.4.4 → vc20/0.4.5
        versionCode = 20
        versionName = "0.4.5"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        val storePath = releaseSigningEnv["DSHMOBILE_RELEASE_STORE_FILE"]
        if (storePath != null) {
            create("release") {
                storeFile = file(storePath)
                storePassword = releaseSigningEnv["DSHMOBILE_RELEASE_STORE_PASSWORD"]
                keyAlias = releaseSigningEnv["DSHMOBILE_RELEASE_KEY_ALIAS"]
                keyPassword = releaseSigningEnv["DSHMOBILE_RELEASE_KEY_PASSWORD"]
            }
        }
    }

    buildTypes {
        debug {
            // 默认 debug 签名（测试期用）。
        }
        release {
            // 正式 release 签名（受控环境变量注入，缺失时上面的 fail-closed 检查终止构建）。
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        // BuildConfig.DEBUG：仅用于 debug-only 本地传输策略（ws://127.0.0.1:<port> via adb reverse）；
        // release 中为编译期常量 false → RelayUrlPolicy.STRICT（仅 wss://）。
        buildConfig = true
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
            // OkHttp/OkHttp-TLS 的 META-INF 版本文件与许可证条目；NOTICE 清单见 app/src/main/assets/THIRD_PARTY_NOTICES.md
            excludes += "/META-INF/okhttp.kotlin_module"
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

// JVM 单测只读复用 packages/protocol/vectors（与 :core 测试同一事实来源，不复制）
tasks.withType<Test>().configureEach {
    val vectorsDir = rootProject.layout.projectDirectory.dir("../../packages/protocol/vectors")
    systemProperty("dshmobile.vectors.dir", vectorsDir.asFile.absolutePath)
}

dependencies {
    implementation(project(":core"))
    // OTA M4：Ed25519 验签（与 :core X25519 同版本 1.80.2；不自造算法）
    implementation(libs.bouncycastle.bcprov)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    debugImplementation(libs.androidx.compose.ui.tooling)

    // M1b 基础设施（已批准；无 ML Kit / 无 sherpa-onnx）
    implementation(libs.androidx.datastore.preferences)
    // 0.3.0 保活二期：WorkManager 周期探测兜底（≥15min 系统下限）
    implementation(libs.androidx.work.runtime.ktx)
    implementation(libs.okhttp)
    implementation(libs.androidx.camera.core)
    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
    implementation(libs.zxing.core)

    testImplementation(libs.junit)
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.okhttp.tls)

    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.core)
}

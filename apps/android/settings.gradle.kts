// Android 客户端 — settings（M0 工程骨架）
// 依据：docs/Android版准备方案-20261219.md §8A与 Android版里程碑计划-20261219.md M0。
pluginManagement {
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "dshmobile-android"

include(":app")
include(":core")

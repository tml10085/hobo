plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.hobo.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // 固定的正式签名：CI 从仓库 Secrets 解出密钥库并通过环境变量传进来，
    // 这样每次构建签名一致，手机上能直接覆盖升级。没配置时（本地调试）退回 debug 签名。
    val releaseKeystore = System.getenv("ANDROID_KEYSTORE_PATH")?.trim().orEmpty()
    val hasReleaseKeystore = releaseKeystore.isNotEmpty() && file(releaseKeystore).exists()
    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = file(releaseKeystore)
                storeType = "PKCS12"
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")?.trim()
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")?.trim()
                keyPassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")?.trim()
            }
        }
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.hobo.app"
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
        // 真机 release/profile 默认开启 Impeller 以获得原生模糊、液态玻璃与超椭圆硬件加速；
        // debug 包在下方单独关掉，规避部分模拟器 Vulkan 驱动卡死问题。
        manifestPlaceholders["enableImpeller"] = "true"
    }

    buildTypes {
        debug {
            manifestPlaceholders["enableImpeller"] = "false"
        }
        release {
            signingConfig = signingConfigs.getByName(
                if (hasReleaseKeystore) "release" else "debug",
            )
            // Room / WorkManager 的反射入口需要额外 keep 规则，否则 R8 会裁掉
            // WorkDatabase_Impl 的构造器导致启动崩溃（见 proguard-rules.pro）。
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")

    // 后台定时补拉通知（应用被杀后也能定期检查新评论 / 新赞）。
    implementation("androidx.work:work-runtime:2.9.1")
}

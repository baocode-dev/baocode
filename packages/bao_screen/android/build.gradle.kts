import com.android.Version
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinAndroidProjectExtension

plugins {
    id("com.android.library")
}

group = "dev.baocode.bao_screen"
version = "0.1.0"

// AGP 9+ compiles Kotlin natively when built-in Kotlin is enabled (the default),
// while apps created or migrated by Flutter disable it via android.builtInKotlin=false.
// Apply KGP whenever built-in Kotlin is not active so the plugin builds cleanly in
// both AGP 8 and AGP 9 (with or without built-in Kotlin).
val agpMajor = Version.ANDROID_GRADLE_PLUGIN_VERSION.substringBefore('.').toInt()
val builtInKotlin = agpMajor >= 9 &&
    (findProperty("android.builtInKotlin")?.toString() ?: "true").toBoolean()
if (!builtInKotlin) {
    apply(plugin = "kotlin-android")
}

val resolvedCompileSdk = runCatching {
    val flutterExt = rootProject.findProject(":app")?.extensions?.findByName("flutter")
    flutterExt?.javaClass?.getMethod("getCompileSdkVersion")?.invoke(flutterExt) as? Int
}.getOrNull() ?: 35

android {
    namespace = "dev.baocode.bao_screen"
    compileSdk = resolvedCompileSdk

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main") {
            java.srcDir("src/main/kotlin")
        }
        getByName("test") {
            java.srcDir("src/test/kotlin")
        }
    }

    defaultConfig {
        minSdk = 24
    }

    testOptions {
        unitTests {
            all { test ->
                test.useJUnitPlatform()
                test.outputs.upToDateWhen { false }
                test.testLogging {
                    events("passed", "skipped", "failed", "standardOut", "standardError")
                    showStandardStreams = true
                }
            }
        }
    }
}

fun configureKotlin() {
    extensions.configure(KotlinAndroidProjectExtension::class.java) {
        compilerOptions {
            jvmTarget = JvmTarget.JVM_17
        }
    }
}
if (extensions.findByName("kotlin") != null) {
    configureKotlin()
} else {
    plugins.withId("org.jetbrains.kotlin.android") { configureKotlin() }
}

dependencies {
    testImplementation("org.jetbrains.kotlin:kotlin-test")
}

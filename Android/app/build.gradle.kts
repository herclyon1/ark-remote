import java.util.Properties

plugins {
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.android.application)
    id("skip-build-plugin")
}

skip {
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.fromTarget(libs.versions.jvm.get().toString())
    }
}


// Local untracked host/env overrides (never commit personal IPs or secrets to public repo).
// Priority: env ARK_TOUCHPAD_HOSTS > -PARK_TOUCHPAD_HOSTS > Android/local.properties > ~/.config/ark/push.env > "".
fun loadLocalArkEnv(): Map<String, String> {
    val out = LinkedHashMap<String, String>()
    val pushEnv = File(System.getProperty("user.home"), ".config/ark/push.env")
    if (pushEnv.isFile) {
        pushEnv.readLines().forEach { raw ->
            val line = raw.trim()
            if (line.isNotEmpty() && !line.startsWith("#") && '=' in line) {
                val idx = line.indexOf('=')
                val k = line.substring(0, idx).removePrefix("export ").trim()
                val v = line.substring(idx + 1).trim().trim('"', '\'')
                if (k.isNotEmpty() && v.isNotEmpty()) out[k] = v
            }
        }
    }
    val localPropsFile = rootProject.file("local.properties")
    if (localPropsFile.isFile) {
        val props = Properties()
        localPropsFile.inputStream().use { props.load(it) }
        props.stringPropertyNames().forEach { k ->
            val v = props.getProperty(k)?.trim()
            if (!v.isNullOrEmpty()) out[k] = v
        }
    }
    return out
}
val arkLocalEnv = loadLocalArkEnv()
val arkTouchpadHosts = (
    System.getenv("ARK_TOUCHPAD_HOSTS")?.trim()?.takeIf { it.isNotEmpty() }
        ?: (project.findProperty("ARK_TOUCHPAD_HOSTS") as? String)?.trim()?.takeIf { it.isNotEmpty() }
        ?: arkLocalEnv["ark.touchpad.hosts"]
        ?: arkLocalEnv["ARK_TOUCHPAD_HOSTS"]
        ?: ""
).replace("\\", "\\\\").replace("\"", "\\\"")

android {
    namespace = group as String
    compileSdk = libs.versions.android.sdk.compile.get().toInt()
    // the installed NDK (skip-env.sh ANDROID_NDK_HOME); without it AGP looks for its own default NDK version,
    // does not find it, and packages the .so files unstripped ("Unable to strip the following libraries")
    ndkVersion = "30.0.16248370"
    compileOptions {
        sourceCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
        targetCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
    }
    packaging {
        jniLibs {
            // no keepDebugSymbols: AGP strips the .debug_* sections from the Swift .so files
            pickFirsts.add("**/*.so")
            // compress JNI .so files: a smaller APK for Skip Fuse apps, at some cost at install time
            useLegacyPackaging = true
        }
        // compress the dex files too: with minSdk >= 28 AGP stores them uncompressed (DexPackaging.kt); ~14.5 MB of dex
        // gzips to ~4.9 MB, so the APK download shrinks ~9.5 MB at the cost of that much more space after install
        dex {
            useLegacyPackaging = true
        }
    }

    defaultConfig {
        minSdk = libs.versions.android.sdk.min.get().toInt()
        targetSdk = libs.versions.android.sdk.compile.get().toInt()
        // arm64 phones only: armeabi-v7a and x86_64 each added ~130 MB of Swift libraries
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
        buildConfigField("String", "ARK_TOUCHPAD_HOSTS", "\"$arkTouchpadHosts\"")
        // skip.tools.skip-build-plugin will automatically use Skip.env properties for:
        // applicationId = ANDROID_APPLICATION_ID ?? PRODUCT_BUNDLE_IDENTIFIER
        // versionCode = CURRENT_PROJECT_VERSION
        // versionName = MARKETING_VERSION
    }

    buildFeatures {
        buildConfig = true
    }

    // assets/ark_build.gitrev (arkGitRev below) is stored, not deflated: redmi_adb.py can then find the commit in the
    // phone's base.apk with grep when the phone has no unzip
    androidResources {
        noCompress.add("gitrev")
    }

    lint {
        disable.add("Instantiatable")
        disable.add("MissingPermission")
    }

    // Robolectric reads the merged resources and manifest (IdStateSaverTest)
    testOptions {
        unitTests {
            isIncludeAndroidResources = true
        }
    }

    dependenciesInfo {
        // Disables dependency metadata when building APKs.
        includeInApk = false
        // Disables dependency metadata when building Android App Bundles.
        includeInBundle = false
    }

    // default signing configuration tries to load from keystore.properties
    // see: https://skip.dev/docs/deployment/#export-signing
    // The repo is public, so the key lives outside it: when there is no Android/app/keystore.properties,
    // read ~/.config/ark/ark-remote-signing.properties (same keys: keyAlias, storeFile, storePassword, keyPassword).
    signingConfigs {
        val keystorePropertiesFile = file("keystore.properties").takeIf { it.isFile }
            ?: File(System.getProperty("user.home"), ".config/ark/ark-remote-signing.properties")
        create("release") {
            if (keystorePropertiesFile.isFile) {
                val keystoreProperties = Properties()
                keystoreProperties.load(keystorePropertiesFile.inputStream())
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            } else {
                // when there is no keystore.properties file, fall back to signing with debug config
                logger.warn("w: no release signing properties at ${keystorePropertiesFile}; the release build is signed with the DEBUG key")
                keyAlias = signingConfigs.getByName("debug").keyAlias
                keyPassword = signingConfigs.getByName("debug").keyPassword
                storeFile = signingConfigs.getByName("debug").storeFile
                storePassword = signingConfigs.getByName("debug").storePassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            isDebuggable = false // can be set to true for debugging release build, but needs to be false when uploading to store
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        // fast: only for putting a change on his Redmi over adb (gradle :app:assembleFast). Same signing key, so it
        // installs over the release build without uninstalling; no R8 shrinking, which took most of a ~4 min build
        // for a one-file change (the owner, 10-29: 「最好十几秒几十秒搞完」). Libraries have no fast type: use release.
        create("fast") {
            initWith(getByName("release"))
            isMinifyEnabled = false
            isShrinkResources = false
            matchingFallbacks += listOf("release")
        }
    }
}

// assets/ark_build.gitrev in every APK: the commit it was built from, 「ARK_GIT_REV=<40 hex>\nDIRTY=<0|1>\n」.
// 11-20: a 58 built from main went over the Redmi's 57 from d-1027-clicker-backup, and 28 commits of features
// (触控板, 老板键, 蓝牙连点, 格子测速) left the phone with nothing to stop it. redmi_adb.py (install, check-lineage) reads
// this file from the new APK and from the phone's base.apk and refuses an install whose commit does not contain the
// phone's. DIRTY=1: the working tree had uncommitted changes to tracked files (the build's own Package.resolved
// counts too), so the APK is that commit plus local edits. versionName and versionCode are not touched.
abstract class ArkGitRevTask : DefaultTask() {
    @get:Input abstract val rev: Property<String>
    @get:Input abstract val dirty: Property<String>
    @get:OutputDirectory abstract val outputDir: DirectoryProperty

    @TaskAction
    fun write() {
        val dir = outputDir.get().asFile
        dir.deleteRecursively()
        dir.mkdirs()
        File(dir, "ark_build.gitrev").writeText("ARK_GIT_REV=${rev.get()}\nDIRTY=${dirty.get()}\n")
    }
}

// git runs when the task's inputs are read, so every build writes the commit it is built from; without git (or
// outside a checkout) the file says unknown, and redmi_adb.py then checks every commit whose Skip.env has this APK's
// versionCode, as for the APKs before this (never the repo's HEAD: that let 58 over 57 on 11-20)
val arkGitHead = providers.exec {
    commandLine("git", "-C", projectDir.absolutePath, "rev-parse", "HEAD")
    isIgnoreExitValue = true
}.standardOutput.asText.map { out -> out.trim().takeIf { Regex("[0-9a-f]{40}").matches(it) } ?: "unknown" }
val arkGitDirty = providers.exec {
    commandLine("git", "-C", projectDir.absolutePath, "status", "--porcelain", "--untracked-files=no")
    isIgnoreExitValue = true
}.standardOutput.asText.map { out -> if (out.isBlank()) "0" else "1" }

androidComponents {
    onVariants { variant ->
        val task = tasks.register<ArkGitRevTask>("arkGitRev" + variant.name.replaceFirstChar { it.uppercase() }) {
            rev.set(arkGitHead)
            dirty.set(arkGitDirty)
        }
        variant.sources.assets?.addGeneratedSourceDirectory(task, ArkGitRevTask::outputDir)
    }
}

// Local unit tests (src/test, run on the JVM: gradle :app:testDebugUnitTest). JUnit 4.13.2 is the current JUnit 4
// release. "By default, the source files for local unit tests are placed in module-name/src/test/."
// (https://developer.android.com/training/testing/local-tests)
dependencies {
    testImplementation("junit:junit:4.13.2")
    // IdStateSaverTest composes skip-ui views on the JVM. Robolectric runs Android code in local tests ("Robolectric
    // ... lets you run your tests on the JVM", https://developer.android.com/training/testing/local-tests/robolectric);
    // the compose test rule needs ui-test-junit4, and its ComponentActivity comes from ui-test-manifest in the debug
    // manifest (https://developer.android.com/develop/ui/compose/testing#setup). Versions: the Skip catalogs' own
    // (robolectric 4.16.1, androidx.test.ext junit 1.3.0, Compose from the Compose BOM that skip-ui applies).
    testImplementation(testLibs.robolectric)
    // Robolectric 4.16.1 brings ASM 9.8, which cannot read this JDK's class files ("Unsupported class file major version
    // 71" = Java 27, measured 10-14); the Skip catalog's newer ASM (9.10, which skip-ui's own tests add) can
    testImplementation(testLibs.asm)
    testImplementation(testLibs.androidx.test.ext.junit)
    testImplementation(libs.androidx.compose.ui.test.junit4)
    debugImplementation(libs.androidx.compose.ui.test.manifest)
}

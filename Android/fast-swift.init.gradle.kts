// Init script for quick Android builds: skip gradle -p Android -I fast-swift.init.gradle.kts (the -I path is relative to Android/) :app:assembleFast
//
// The Swift half of the app (the ArkRemote module, Skip Fuse) is compiled for Android by buildAndroidSwiftPackageRelease
// in Skip's included build (:skipstone:ArkRemote), which Skip generates to build armeabi-v7a, arm64-v8a and x86_64 on
// every run (`skip android build --arch automatic`), Swift changed or not: 1m42s of a 2m04s fast build after a one-line
// Kotlin change (10-29 gradle --profile). Only arm64-v8a is packaged (app abiFilters), so build just that (37 s with no
// change), and give the task its inputs and output so Gradle skips it when no Swift source changed (the owner, 10-29:
// 「最好十几秒几十秒搞完」). It is an init script because an included build's tasks cannot be configured from the
// app's own build script; Gradle applies init scripts to every build of a composite.
interface ArkSwiftExecOps { @get:javax.inject.Inject val execOps: org.gradle.process.ExecOperations }

allprojects {
    if (name != "ArkRemote") return@allprojects
    val product = name
    afterEvaluate {
        tasks.findByName("buildAndroidSwiftPackageRelease")?.apply {
            val swiftDir = layout.projectDirectory.dir("src/main/swift").asFile
            val outDir = layout.buildDirectory.get().asFile
            inputs.dir(swiftDir.resolve("Sources").canonicalFile).withPropertyName("sources")
            inputs.files(swiftDir.resolve("Package.swift"), swiftDir.resolve("Package.resolved")).withPropertyName("package")
            inputs.dir(swiftDir.resolve("Packages")).withPropertyName("packages")
            outputs.dir(outDir.resolve("jni-libs/arm64-v8a")).withPropertyName("arm64Libs")
            val ops = objects.newInstance(ArkSwiftExecOps::class.java).execOps
            val skipcmd = listOf("/opt/homebrew/bin/skip").firstOrNull { File(it).exists() } ?: "skip"
            val projectDirFile = projectDir
            actions.clear()
            doLast {
                ops.exec {
                    workingDir(projectDirFile)
                    commandLine(skipcmd, "android", "build", "-d", "$outDir/jni-libs", "--package-path", "$swiftDir",
                        "--configuration", "release", "--product", product, "--scratch-path", "$outDir/swift",
                        "--arch", "aarch64", "-Xcc", "-fPIC", "-Xswiftc", "-DSKIP_BRIDGE", "-Xswiftc", "-DTARGET_OS_ANDROID",
                        "-Xswiftc", "-Xfrontend", "-Xswiftc", "-no-clang-module-breadcrumbs", "-Xswiftc", "-module-cache-path",
                        "-Xswiftc", "$outDir/swift/module-cache/$product")
                    environment("SKIP_BRIDGE", "1")
                    environment("TARGET_OS_ANDROID", "1")
                    environment("DEVELOPER_DIR", "")
                }
            }
            logger.lifecycle("fast-swift: $path builds arm64-v8a only, skipped when no Swift source changed")
        }
    }
}

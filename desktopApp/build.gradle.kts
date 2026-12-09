import org.jetbrains.compose.desktop.application.dsl.TargetFormat

// StePlayer for Windows: Compose Multiplatform desktop app on the shared Kotlin core, libVLC player.
// Run (any OS, needs VLC 3 installed or STEPLAYER_VLC=<dir with libvlc>):  ./gradlew :desktopApp:run
// Windows app image / MSI (on Windows):                                   ./gradlew :desktopApp:createDistributable / packageMsi
// libVLC for the Windows package lives in resources/windows-x64/vlc (downloaded by scripts/fetch-vlc.sh, not in git).

plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.compose.multiplatform)
    alias(libs.plugins.compose.compiler)
}

val appVersion = "1.1.3"

kotlin {
    jvmToolchain(21)
    compilerOptions {
        optIn.addAll("kotlin.time.ExperimentalTime", "kotlinx.coroutines.ExperimentalCoroutinesApi")
    }
}

dependencies {
    implementation(project(":shared"))
    implementation(compose.desktop.currentOs)
    implementation(compose.material3)
    implementation(libs.cmp.material.icons.extended)
    implementation(libs.kotlinx.coroutines.swing)
    implementation(libs.jb.lifecycle.viewmodel.compose)
    implementation(libs.jb.lifecycle.runtime.compose)
    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)
    implementation(libs.coil.svg)
    implementation(libs.okhttp)
    implementation(libs.ktor.client.core)
    implementation(libs.ktor.client.okhttp)
    implementation(libs.sqldelight.sqlite.driver)
    implementation(libs.jna)
    implementation(libs.jna.platform)
    implementation(libs.zxing.core)
    testImplementation(kotlin("test"))
}


// Development tools (libVLC smoke test, off-screen screenshots): own source set, never in the package.
val dev: SourceSet by sourceSets.creating {
    compileClasspath += sourceSets["main"].output + sourceSets["main"].compileClasspath
    runtimeClasspath += sourceSets["main"].output + sourceSets["main"].runtimeClasspath
}

compose.desktop {
    application {
        mainClass = "com.steplayer.desktop.MainKt"
        jvmArgs += listOf("-Dfile.encoding=UTF-8", "-Xss2m")
        nativeDistributions {
            targetFormats(TargetFormat.Msi)
            packageName = "StePlayer"
            packageVersion = appVersion
            description = "StePlayer"
            vendor = "SteDev88"
            copyright = "SteDev88"
            appResourcesRootDir.set(project.layout.projectDirectory.dir("resources"))
            modules("java.instrument", "java.management", "java.prefs", "java.sql", "java.naming", "jdk.unsupported", "jdk.crypto.ec")
            windows {
                iconFile.set(project.file("icons/icon.ico"))
                menuGroup = "StePlayer"
                shortcut = true
                dirChooser = true
                perUserInstall = true
                upgradeUuid = "8B1A5D3E-6C2F-4E7A-9B0D-2F4C6A8E1D35"
            }
        }
        buildTypes.release.proguard { isEnabled.set(false) }
    }
}

// ---------------------------------------------------------------------------------------------------------------
// Texts: the Android strings.xml (single source, Italian) becomes `object R { object string { … } }`, so the
// screens ported from androidApp keep `R.string.x` (here the string itself) and stay in sync with Android.
abstract class GenerateStrings : DefaultTask() {
    @get:InputFile abstract val input: RegularFileProperty
    /** Desktop wording that replaces some Android texts (same string names). */
    @get:InputFile abstract val overrides: RegularFileProperty
    @get:OutputDirectory abstract val output: DirectoryProperty

    @TaskAction fun run() {
        val doc = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(input.get().asFile)
        val nodes = doc.getElementsByTagName("string")
        val over = HashMap<String, String>()
        javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(overrides.get().asFile)
            .getElementsByTagName("string").let { l -> for (k in 0 until l.length) (l.item(k) as org.w3c.dom.Element).let { over[it.getAttribute("name")] = it.textContent } }
        val sb = StringBuilder("// Generated from androidApp/src/main/res/values/strings.xml by :desktopApp:generateStrings. Do not edit.\n")
        sb.append("package com.steplayer.app\n\n@Suppress(\"ClassName\", \"ObjectPropertyName\")\nobject R {\n    object string {\n")
        val texts = ArrayList<String>()
        for (i in 0 until nodes.length) {
            val e = nodes.item(i) as org.w3c.dom.Element
            var v = over[e.getAttribute("name")] ?: e.textContent
            if (v.length >= 2 && v.startsWith("\"") && v.endsWith("\"")) v = v.substring(1, v.length - 1)
            val un = StringBuilder()
            var j = 0
            while (j < v.length) {
                val c = v[j]
                if (c == '\\' && j + 1 < v.length) {
                    when (val n = v[j + 1]) { 'n' -> un.append('\n'); 't' -> un.append('\t'); else -> un.append(n) }
                    j += 2
                } else { un.append(c); j++ }
            }
            texts += un.toString().replace("\\", "\\\\").replace("\"", "\\\"").replace("\$", "\\\$").replace("\n", "\\n").replace("\t", "\\t")
            sb.append("        const val `").append(e.getAttribute("name")).append("`: Int = ").append(i).append("\n")
        }
        sb.append("    }\n\n    object drawable {\n        const val ic_brand: Int = 0\n    }\n\n")
        sb.append("    /** Texts by string id (Italian, like the Android app). */\n    val texts: Array<String> = arrayOf(\n")
        texts.forEach { sb.append("        \"").append(it).append("\",\n") }
        sb.append("    )\n}\n")
        val dir = output.get().asFile.resolve("com/steplayer/app")
        dir.mkdirs()
        dir.resolve("R.kt").writeText(sb.toString())
    }
}

val generateStrings = tasks.register<GenerateStrings>("generateStrings") {
    input.set(rootProject.layout.projectDirectory.file("androidApp/src/main/res/values/strings.xml"))
    overrides.set(layout.projectDirectory.file("src/main/strings-desktop.xml"))
    output.set(layout.buildDirectory.dir("generated/strings"))
}
kotlin.sourceSets.named("main") { kotlin.srcDir(generateStrings) }

// Development: libVLC binding smoke test (./gradlew :desktopApp:vlcSmoke -Purl=<stream> [-Pout=frame.png]).
tasks.register<JavaExec>("vlcSmoke") {
    classpath = dev.runtimeClasspath
    mainClass.set("com.steplayer.desktop.dev.VlcSmokeKt")
    args = listOf(providers.gradleProperty("url").getOrElse(""), providers.gradleProperty("out").getOrElse("frame.png"))
    environment("STEPLAYER_VLC", providers.environmentVariable("STEPLAYER_VLC").getOrElse(""))
}

// Development: off-screen screenshots of the main screens (./gradlew :desktopApp:uiShots -Pout=<dir> [-Pserver=<url>]).
tasks.register<JavaExec>("uiShots") {
    classpath = dev.runtimeClasspath
    mainClass.set("com.steplayer.desktop.dev.UiShotsKt")
    args = listOf(providers.gradleProperty("out").getOrElse("shots"), providers.gradleProperty("server").getOrElse("http://127.0.0.1:8080"))
    environment("STEPLAYER_VLC", providers.environmentVariable("STEPLAYER_VLC").getOrElse(""))
    providers.gradleProperty("shots").orNull?.let { systemProperty("shots", it) }
    providers.gradleProperty("store").orNull?.let { systemProperty("store", it) }
    systemProperty("steplayer.dataDir", providers.gradleProperty("dataDir").getOrElse(layout.buildDirectory.dir("dev-data").get().asFile.absolutePath))
}

// Development: mouse clicks on the real UI root, off screen (./gradlew :desktopApp:uiClicks -Pout=<dir> [-Pserver=<url>]).
// Fails when a click does not do what it should.
tasks.register<JavaExec>("uiClicks") {
    classpath = dev.runtimeClasspath
    mainClass.set("com.steplayer.desktop.dev.UiClicksKt")
    args = listOf(providers.gradleProperty("out").getOrElse("clicks"), providers.gradleProperty("server").getOrElse("http://127.0.0.1:8080"))
    environment("STEPLAYER_VLC", providers.environmentVariable("STEPLAYER_VLC").getOrElse(""))
    // A new installation every time (the player's "open in full screen" and the like start from their defaults).
    val data = providers.gradleProperty("dataDir").getOrElse(layout.buildDirectory.dir("dev-data-clicks").get().asFile.absolutePath)
    systemProperty("steplayer.dataDir", data)
    doFirst { File(data).deleteRecursively() }
}

// Development: the same, on the real window (./gradlew :desktopApp:windowClicks -Pout=<dir> [-Pinput=robot|awt]):
// the app starts as for the user and is used with the operating system's mouse (Windows) or with posted mouse events.
tasks.register<JavaExec>("windowClicks") {
    classpath = dev.runtimeClasspath
    mainClass.set("com.steplayer.desktop.dev.WindowClicksKt")
    args = listOf(providers.gradleProperty("out").getOrElse("clicks"), providers.gradleProperty("server").getOrElse("http://127.0.0.1:8080"))
    environment("STEPLAYER_VLC", providers.environmentVariable("STEPLAYER_VLC").getOrElse(""))
    providers.gradleProperty("input").orNull?.let { systemProperty("input", it) }
    val data = providers.gradleProperty("dataDir").getOrElse(layout.buildDirectory.dir("dev-data-window").get().asFile.absolutePath)
    systemProperty("steplayer.dataDir", data)
    doFirst { File(data).deleteRecursively() }
}

// Development: full screen is never a trap (./gradlew :desktopApp:fullscreenExit -Pout=<dir> [-Pinput=robot|awt]):
// on the real window every way in and out of full screen, from every kind of screen and from the player.
tasks.register<JavaExec>("fullscreenExit") {
    classpath = dev.runtimeClasspath
    mainClass.set("com.steplayer.desktop.dev.FullscreenExitKt")
    args = listOf(providers.gradleProperty("out").getOrElse("clicks"), providers.gradleProperty("server").getOrElse("http://127.0.0.1:8080"))
    environment("STEPLAYER_VLC", providers.environmentVariable("STEPLAYER_VLC").getOrElse(""))
    providers.gradleProperty("input").orNull?.let { systemProperty("input", it) }
    val data = providers.gradleProperty("dataDir").getOrElse(layout.buildDirectory.dir("dev-data-fullscreen").get().asFile.absolutePath)
    systemProperty("steplayer.dataDir", data)
    doFirst { File(data).deleteRecursively() }
}

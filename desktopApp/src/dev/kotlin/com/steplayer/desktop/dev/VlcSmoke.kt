package com.steplayer.desktop.dev

import com.steplayer.app.player.vlc.LibVlcLoader
import com.steplayer.app.player.vlc.VlcPlayer
import org.jetbrains.skia.EncodedImageFormat
import java.io.File

/** Development check of the libVLC binding: plays a URL for a few seconds, prints events/tracks/stats, saves a frame. */
fun main(args: Array<String>) {
    val url = args.getOrNull(0) ?: error("url")
    val out = File(args.getOrNull(1) ?: "frame.png").absoluteFile.also { it.parentFile?.mkdirs() }
    println("libVLC: ${LibVlcLoader.versionInfo() ?: LibVlcLoader.failureMessage()}")
    val player = VlcPlayer(hardwareDecoding = true) { println("event: $it") }
    player.open(url, "StePlayer/Test", null, 1500, 0, isLive = false)
    Thread.sleep(6000)
    println("time=${player.timeMs} length=${player.lengthMs} playing=${player.isPlaying} seekable=${player.isSeekable}")
    println("audio=${player.audioTracks()} selected=${player.selectedAudio}")
    println("subs=${player.subtitleTracks()}")
    println("stats=${player.stats()}")
    println("frame=${player.frames.width}x${player.frames.height} count=${player.frames.counter.get()}")
    player.seek(30_000); Thread.sleep(2000)
    println("after seek time=${player.timeMs}")
    player.frames.snapshot()?.let { img -> out.writeBytes(img.encodeToData(EncodedImageFormat.PNG)!!.bytes); println("saved $out") }
    player.close()
    println("closed")
}

package com.steplayer.app.ui.update

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.SystemUpdate
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.install.model.UpdateAvailability
import com.google.android.play.core.ktx.requestAppUpdateInfo
import com.steplayer.app.R
import com.steplayer.app.ui.components.PrimaryButton
import com.steplayer.app.ui.components.SecondaryButton
import com.steplayer.app.ui.components.requestFocusWhenReady
import com.steplayer.app.ui.theme.Palette

/**
 * "Nuova versione disponibile": at startup asks Google Play whether a newer version of the app is published
 * (Play in-app updates API) and, if so, offers a button straight to the app's store page.
 *
 * Only for installs from Google Play (phones, tablets, Google TV / Android TV): the same APK installed from the
 * Amazon Appstore or sideloaded has no store to ask, and stays silent. Shown at most once a day per version, so
 * "Più tardi" doesn't nag on every launch.
 */
object UpdateCheck {
    private const val PLAY_STORE = "com.android.vending"
    private const val PREFS = "update_prompt"
    private const val ONCE_PER_MS = 24L * 60 * 60 * 1000

    /** DEBUG builds only: `am start ... --ei steplayer_demo_update <versionCode>` shows the popup (screenshots, tests). */
    const val EXTRA_DEMO = "steplayer_demo_update"

    data class Offer(val versionCode: Int)

    suspend fun find(context: Context): Offer? {
        if (installer(context) != PLAY_STORE) return null
        return runCatching {
            val info = AppUpdateManagerFactory.create(context).requestAppUpdateInfo()
            if (info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE) Offer(info.availableVersionCode()) else null
        }.getOrNull() // offline, Play services missing or outdated: no popup
    }

    fun shouldShow(context: Context, offer: Offer): Boolean {
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val sameVersion = p.getInt("version", -1) == offer.versionCode
        return !sameVersion || System.currentTimeMillis() - p.getLong("shownAt", 0) > ONCE_PER_MS
    }

    fun markShown(context: Context, offer: Offer) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putInt("version", offer.versionCode).putLong("shownAt", System.currentTimeMillis()).apply()
    }

    /** The app's page in the Play Store app; the web page if the Play Store app can't be opened. */
    fun openStore(context: Context) {
        val id = context.packageName.removeSuffix(".debug")
        val market = Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$id")).setPackage(PLAY_STORE)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { context.startActivity(market) }.onFailure {
            runCatching {
                context.startActivity(
                    Intent(Intent.ACTION_VIEW, Uri.parse("https://play.google.com/store/apps/details?id=$id")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }
        }
    }

    private fun installer(context: Context): String? = runCatching {
        val pm = context.packageManager
        if (Build.VERSION.SDK_INT >= 30) pm.getInstallSourceInfo(context.packageName).installingPackageName
        else @Suppress("DEPRECATION") pm.getInstallerPackageName(context.packageName)
    }.getOrNull()
}

/** Checks once at startup and shows the popup when a newer version is on the store. [demoVersion]: DEBUG only. */
@Composable
fun UpdatePromptHost(demoVersion: Int? = null) {
    val context = LocalContext.current
    var offer by remember { mutableStateOf<UpdateCheck.Offer?>(null) }
    LaunchedEffect(Unit) {
        val found = demoVersion?.let { UpdateCheck.Offer(it) }
            ?: UpdateCheck.find(context)?.takeIf { UpdateCheck.shouldShow(context, it) }
        if (found != null) {
            UpdateCheck.markShown(context, found)
            offer = found
        }
    }
    if (offer == null) return
    val focus = remember { FocusRequester() }
    // TV remote: focus starts on "Aggiorna", so one OK opens the store.
    LaunchedEffect(Unit) { focus.requestFocusWhenReady() }
    Dialog(
        onDismissRequest = { offer = null },
        properties = DialogProperties(dismissOnClickOutside = false, usePlatformDefaultWidth = false),
    ) {
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.55f)).padding(24.dp), contentAlignment = Alignment.Center) {
            Column(
                Modifier.widthIn(max = 460.dp).fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(Palette.SurfaceElevated).padding(28.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Box(
                    Modifier.size(64.dp).clip(RoundedCornerShape(20.dp)).background(Palette.AccentGradient),
                    contentAlignment = Alignment.Center,
                ) { Icon(Icons.Rounded.SystemUpdate, null, tint = Palette.OnAccent, modifier = Modifier.size(34.dp)) }
                Spacer(Modifier.height(18.dp))
                Text(stringResource(R.string.update_title), style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
                Spacer(Modifier.height(8.dp))
                Text(stringResource(R.string.update_message), color = Palette.TextSecondary, textAlign = TextAlign.Center)
                Spacer(Modifier.height(24.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    SecondaryButton(stringResource(R.string.update_later), onClick = { offer = null }, modifier = Modifier.weight(1f))
                    PrimaryButton(
                        stringResource(R.string.update_now),
                        onClick = { offer = null; UpdateCheck.openStore(context) },
                        modifier = Modifier.weight(1f).focusRequester(focus),
                    )
                }
            }
        }
    }
}

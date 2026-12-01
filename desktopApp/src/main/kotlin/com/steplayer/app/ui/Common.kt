package com.steplayer.app.ui

import androidx.compose.runtime.Composable
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewmodel.compose.viewModel
import com.steplayer.app.StePlayerApp
import com.steplayer.app.app
import com.steplayer.app.platform.Context
import com.steplayer.app.platform.LocalContext

@Composable
fun rememberApp(): StePlayerApp = LocalContext.current.app

/** ViewModel factory with access to the app container (manual DI). */
@Composable
inline fun <reified VM : ViewModel> appViewModel(key: String? = null, crossinline create: (StePlayerApp) -> VM): VM {
    val app = LocalContext.current.app
    return viewModel(key = key) { create(app) }
}

fun Context.toast(text: String) = com.steplayer.app.platform.Toasts.show(text)

package com.tandem.app

import android.content.Context
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.view.Gravity
import android.view.WindowInsets
import android.view.WindowManager
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.ComposeView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.setViewTreeLifecycleOwner
import androidx.savedstate.SavedStateRegistry
import androidx.savedstate.SavedStateRegistryController
import androidx.savedstate.SavedStateRegistryOwner
import androidx.savedstate.setViewTreeSavedStateRegistryOwner

/**
 * Compose in a TYPE_APPLICATION_OVERLAY window, over whatever app is open (like Fast
 * Pair's half sheet). Needs SYSTEM_ALERT_WINDOW, which the Mac grants over adb.
 */
object Overlay {
    private val main = Handler(Looper.getMainLooper())

    fun allowed(c: Context) = Settings.canDrawOverlays(c)

    /** A shown overlay window. Main thread only. */
    class Window internal constructor(
        private val wm: WindowManager,
        private val view: ComposeView,
        private val params: WindowManager.LayoutParams,
        private val owner: OverlayOwner,
        /** Height of the navigation bar under a bottom window, in px: pad the content by it. */
        val bottomInsetPx: Int,
        /** Height of the status bar over a top window, in px. */
        val topInsetPx: Int = 0,
        /** Whether this window blurs what's behind it (full-screen windows, when the device allows). */
        val canBlur: Boolean,
    ) {
        var closed = false
            private set
        private var blurAt = 0L

        fun close() {
            if (closed) return
            closed = true
            runCatching { wm.removeView(view) }
            view.disposeComposition()
            owner.destroy()
        }

        /** Blur-behind radius in px; throttled to ~30 updates a second (each one is a window relayout). */
        fun setBlur(radius: Int) {
            if (!canBlur || closed || radius == params.blurBehindRadius) return
            val now = SystemClock.uptimeMillis()
            if (radius != 0 && now - blurAt < 32) return
            blurAt = now
            params.blurBehindRadius = radius
            runCatching { wm.updateViewLayout(view, params) }
        }
    }

    /**
     * Adds a window and composes [content] in it.
     * [fullScreen] windows cover the whole display (system bars and cutout too). Unless
     * [modal], they never take touches and are drawn at 80 % opacity, Android's limit for
     * windows that let touches through. [modal] full-screen windows take every touch (a
     * sheet over a scrim). Bottom windows span the width at the bottom edge and take
     * touches only on themselves.
     */
    fun show(c: Context, fullScreen: Boolean, modal: Boolean = false, top: Boolean = false, content: @Composable (Window) -> Unit) {
        main.post {
            val app = c.applicationContext
            if (!allowed(app)) return@post
            val wm = app.getSystemService(WindowManager::class.java)
            val metrics = wm.currentWindowMetrics
            val bounds = metrics.bounds
            val navBar = metrics.windowInsets.getInsets(WindowInsets.Type.navigationBars()).bottom
            val statusBar = metrics.windowInsets.getInsets(WindowInsets.Type.statusBars()).top
            val passThrough = fullScreen && !modal
            val canBlur = passThrough && wm.isCrossWindowBlurEnabled
            val flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                (if (passThrough) WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE else 0) or
                (if (canBlur) WindowManager.LayoutParams.FLAG_BLUR_BEHIND else 0)
            val params = WindowManager.LayoutParams(
                if (fullScreen) bounds.width() else WindowManager.LayoutParams.MATCH_PARENT,
                if (fullScreen) bounds.height() else WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                flags,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = if (fullScreen) Gravity.TOP or Gravity.START else if (top) Gravity.TOP else Gravity.BOTTOM
                title = "Tandem"
                fitInsetsTypes = 0
                layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                if (passThrough) {
                    alpha = 0.8f
                    blurBehindRadius = 0
                }
            }
            val owner = OverlayOwner()
            val view = ComposeView(app)
            val window = Window(wm, view, params, owner, bottomInsetPx = if (passThrough || top) 0 else navBar, topInsetPx = if (top) statusBar else 0, canBlur = canBlur)
            view.setViewTreeLifecycleOwner(owner)
            view.setViewTreeSavedStateRegistryOwner(owner)
            view.setContent { TandemTheme { content(window) } }
            owner.create()
            runCatching { wm.addView(view, params) }.onFailure { owner.destroy() }
        }
    }
}

/** The minimum a ComposeView needs outside an activity: a resumed lifecycle and a saved-state registry. */
internal class OverlayOwner : LifecycleOwner, SavedStateRegistryOwner {
    private val registry = LifecycleRegistry(this)
    private val saved = SavedStateRegistryController.create(this)
    override val lifecycle: Lifecycle get() = registry
    override val savedStateRegistry: SavedStateRegistry get() = saved.savedStateRegistry

    fun create() {
        saved.performRestore(null)
        registry.currentState = Lifecycle.State.RESUMED
    }

    fun destroy() {
        if (registry.currentState != Lifecycle.State.INITIALIZED) registry.currentState = Lifecycle.State.DESTROYED
    }
}

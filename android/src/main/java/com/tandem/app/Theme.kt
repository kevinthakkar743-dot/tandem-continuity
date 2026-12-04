package com.tandem.app

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.Typography
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight

/** Google Sans Flex, the variable font bundled from shared/res/font, one instance per weight. */
@OptIn(ExperimentalTextApi::class)
private val GoogleSans = FontFamily(
    (300..800 step 100).map { w ->
        Font(R.font.google_sans_flex, FontWeight(w), variationSettings = FontVariation.Settings(FontVariation.weight(w)))
    },
)

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
private val TandemTypography = Typography().run {
    fun TextStyle.g() = copy(fontFamily = GoogleSans)
    Typography(
        displayLarge.g(), displayMedium.g(), displaySmall.g(),
        headlineLarge.g(), headlineMedium.g(), headlineSmall.g(),
        titleLarge.g(), titleMedium.g(), titleSmall.g(),
        bodyLarge.g(), bodyMedium.g(), bodySmall.g(),
        labelLarge.g(), labelMedium.g(), labelSmall.g(),
        displayLargeEmphasized.g(), displayMediumEmphasized.g(), displaySmallEmphasized.g(),
        headlineLargeEmphasized.g(), headlineMediumEmphasized.g(), headlineSmallEmphasized.g(),
        titleLargeEmphasized.g(), titleMediumEmphasized.g(), titleSmallEmphasized.g(),
        bodyLargeEmphasized.g(), bodyMediumEmphasized.g(), bodySmallEmphasized.g(),
        labelLargeEmphasized.g(), labelMediumEmphasized.g(), labelSmallEmphasized.g(),
    )
}

/** Material 3 Expressive with the wallpaper's dynamic colours and Google Sans Flex. Used by the app and its overlays. */
@Composable
fun TandemTheme(content: @Composable () -> Unit) {
    val context = LocalContext.current
    MaterialExpressiveTheme(
        colorScheme = if (isSystemInDarkTheme()) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context),
        motionScheme = MotionScheme.expressive(),
        typography = TandemTypography,
        content = content,
    )
}

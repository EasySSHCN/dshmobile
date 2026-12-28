package com.dshmobile.app.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

// M0 占位配色：仅保证可构建/可显示；正式配色与设计令牌待统一 UI 基线冻结后替换。
private val LightColors = lightColorScheme(
    primary = Color(0xFF2F6BFF),
    secondary = Color(0xFF4F5B76),
)

private val DarkColors = darkColorScheme(
    primary = Color(0xFF9DB8FF),
    secondary = Color(0xFFB9C3DD),
)

@Composable
fun DshMobileTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        content = content,
    )
}

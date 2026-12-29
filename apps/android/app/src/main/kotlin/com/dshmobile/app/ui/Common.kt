package com.dshmobile.app.ui

import android.content.Context
import android.widget.Toast
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** 与 Harmony 0.2.1 页面一致的配色（白卡片 + 浅灰底 + 蓝色主按钮）。 */
object UiColors {
    val BG = Color(0xFFF5F7FA)
    val CARD = Color(0xFFFFFFFF)
    val TEXT = Color(0xFF1F2937)
    val TEXT_SECONDARY = Color(0xFF6B7280)
    val TEXT_TERTIARY = Color(0xFF9CA3AF)
    val PRIMARY = Color(0xFF2563EB)
    val PRIMARY_SOFT = Color(0xFFEEF2F7)
    val DANGER = Color(0xFFDC2626)
    val DANGER_SOFT = Color(0xFFFEE2E2)
    val WARN = Color(0xFFD97706)
    val WARN_SOFT = Color(0xFFFEF3C7)
    val SUCCESS = Color(0xFF16A34A)
    val BANNER_BG = Color(0xFFF0F5FF)
    val BORDER = Color(0xFFE5E7EB)
}

fun Context.toast(message: String) {
    if (message.isEmpty()) return
    Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
}

@Composable
fun StatusBanner(text: String, level: String = "info") {
    if (text.isEmpty()) return
    val color = when (level) {
        "success" -> UiColors.SUCCESS
        "warn" -> UiColors.WARN
        "error" -> UiColors.DANGER
        else -> UiColors.PRIMARY
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(UiColors.BANNER_BG)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text = text, fontSize = 13.sp, color = color)
    }
}

@Composable
fun SectionCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = UiColors.CARD,
        shape = RoundedCornerShape(12.dp),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(6.dp), content = content)
    }
}

@Composable
fun PageTitle(text: String) {
    Text(text = text, fontSize = 19.sp, fontWeight = FontWeight.Bold, color = UiColors.TEXT)
}

@Composable
fun SectionTitle(text: String) {
    Text(text = text, fontSize = 15.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT)
}

@Composable
fun HintText(text: String, color: Color = UiColors.TEXT_TERTIARY, size: Int = 11, modifier: Modifier = Modifier) {
    Text(text = text, fontSize = size.sp, color = color, modifier = modifier)
}

/**
 * 左滑揭示操作区（不自动触发）：横向拖拽露出右侧固定按钮，松手停留；点击按钮由调用方处理。
 * 纵向滚动优先（只消费横向拖拽）；按钮热区由调用方保证 ≥48dp。
 */
@Composable
fun SwipeRevealRow(
    revealWidth: Dp,
    actions: @Composable () -> Unit,
    /** false（拖拽进行中）：禁用横向左滑并收起已揭示的操作区，避免与长按拖拽/点击冲突。 */
    enabled: Boolean = true,
    /** 0.3.3：稳定行 key 跨置顶/普通区移动后，靠 scopeKey 变化显式收起左滑操作区（不再依赖 key 变化重置）。 */
    resetKey: Any? = null,
    content: @Composable () -> Unit,
) {
    val density = LocalDensity.current
    val revealPx = with(density) { revealWidth.toPx() }
    val offset = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(enabled) {
        if (!enabled && offset.value != 0f) offset.animateTo(0f)
    }
    LaunchedEffect(resetKey) {
        if (offset.value != 0f) offset.snapTo(0f)
    }
    Box(modifier = Modifier.fillMaxWidth()) {
        Box(modifier = Modifier.matchParentSize(), contentAlignment = Alignment.CenterEnd) { actions() }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .offset { IntOffset(offset.value.roundToInt(), 0) }
                .then(
                    if (enabled) Modifier.draggable(
                        orientation = Orientation.Horizontal,
                        state = rememberDraggableState { delta ->
                            scope.launch { offset.snapTo((offset.value + delta).coerceIn(-revealPx, 0f)) }
                        },
                        onDragStopped = { velocity ->
                            scope.launch {
                                val target = if (offset.value < -revealPx / 2f || velocity < -600f) -revealPx else 0f
                                offset.animateTo(target)
                            }
                        },
                    ) else Modifier,
                ),
        ) { content() }
    }
}

@Composable
fun PillButton(
    text: String,
    onClick: () -> Unit,
    enabled: Boolean = true,
    primary: Boolean = true,
    danger: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val bg = when {
        !enabled -> Color(0xFFE5E7EB)
        danger -> UiColors.DANGER_SOFT
        primary -> UiColors.PRIMARY
        else -> UiColors.PRIMARY_SOFT
    }
    val fg = when {
        !enabled -> UiColors.TEXT_TERTIARY
        danger -> UiColors.DANGER
        primary -> Color.White
        else -> UiColors.TEXT
    }
    // 紧凑按钮：垂直 6dp / 水平 10dp（较原 8/12 收紧约 20%），文字 13sp 单行不截断；点按区仍≥40dp 高。
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .background(bg)
            .then(if (enabled) Modifier.clickable(onClick = onClick) else Modifier)
            .padding(horizontal = 10.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(text = text, fontSize = 13.sp, color = fg, maxLines = 1)
    }
}

@Composable
fun SelectedPill(
    text: String,
    selected: Boolean,
    onClick: () -> Unit,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
) {
    val bg = when {
        !enabled -> UiColors.PRIMARY_SOFT
        selected -> UiColors.PRIMARY
        else -> UiColors.PRIMARY_SOFT
    }
    val fg = when {
        !enabled -> UiColors.TEXT_TERTIARY
        selected -> Color.White
        else -> UiColors.TEXT
    }
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .background(bg)
            .then(if (enabled) Modifier.clickable(onClick = onClick) else Modifier)
            .padding(horizontal = if (compact) 2.dp else 8.dp, vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            fontSize = if (compact) 11.sp else 12.sp,
            color = fg,
            maxLines = 1,
            softWrap = !compact,
            overflow = if (compact) TextOverflow.Clip else TextOverflow.Ellipsis,
        )
    }
}

/** 弹窗（对齐 Harmony AlertDialog：标题 + 正文 + 取消/确认按钮）。 */
@Composable
fun ConfirmDialog(
    title: String,
    message: String,
    confirmText: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    dismissText: String = "取消",
    singleButton: Boolean = false,
) {
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(text = title, fontSize = 17.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT) },
        text = { Text(text = message, fontSize = 14.sp, color = UiColors.TEXT_SECONDARY) },
        confirmButton = {
            // 紧凑按钮（原 TextButton 默认 48dp 高 → PillButton 紧凑高度）
            PillButton(
                text = confirmText,
                onClick = { if (singleButton) onDismiss() else onConfirm() },
                primary = true,
            )
        },
        dismissButton = if (singleButton) null else {
            { PillButton(text = dismissText, onClick = onDismiss, primary = false) }
        },
        containerColor = UiColors.CARD,
    )
}

/** 文本输入框统一外观（白底、圆角）。 */
@Composable
fun AppTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    singleLine: Boolean = true,
    minLines: Int = 1,
    /** 多行输入最大行数（达到后输入框内部滚动）；单行模式固定为 1 行（保持既有行为）。 */
    maxLines: Int = Int.MAX_VALUE,
) {
    androidx.compose.material3.TextField(
        value = value,
        onValueChange = onValueChange,
        modifier = modifier,
        enabled = enabled,
        singleLine = singleLine,
        minLines = minLines,
        maxLines = if (singleLine) 1 else maxLines,
        placeholder = { Text(text = placeholder, fontSize = 13.sp, color = UiColors.TEXT_TERTIARY) },
        textStyle = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.sp, color = UiColors.TEXT),
        shape = RoundedCornerShape(10.dp),
        colors = androidx.compose.material3.TextFieldDefaults.colors(
            focusedContainerColor = UiColors.CARD,
            unfocusedContainerColor = UiColors.CARD,
            disabledContainerColor = Color(0xFFF3F4F6),
            focusedIndicatorColor = Color.Transparent,
            unfocusedIndicatorColor = Color.Transparent,
            disabledIndicatorColor = Color.Transparent,
            cursorColor = UiColors.PRIMARY,
        ),
    )
}

/**
 * 文本输入框（TextFieldValue 版）：调用方显式管理 text + selection。
 * 用于口令输入框——受控格式化插入连字符时必须同步映射光标，避免 String 版按旧 offset 保留选区导致数字重排。
 */
@Composable
fun AppTextField(
    value: TextFieldValue,
    onValueChange: (TextFieldValue) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    singleLine: Boolean = true,
    minLines: Int = 1,
    /** 多行输入最大行数（达到后输入框内部滚动）；单行模式固定为 1 行（保持既有行为）。 */
    maxLines: Int = Int.MAX_VALUE,
) {
    androidx.compose.material3.TextField(
        value = value,
        onValueChange = onValueChange,
        modifier = modifier,
        enabled = enabled,
        singleLine = singleLine,
        minLines = minLines,
        maxLines = if (singleLine) 1 else maxLines,
        placeholder = { Text(text = placeholder, fontSize = 13.sp, color = UiColors.TEXT_TERTIARY) },
        textStyle = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.sp, color = UiColors.TEXT),
        shape = RoundedCornerShape(10.dp),
        colors = androidx.compose.material3.TextFieldDefaults.colors(
            focusedContainerColor = UiColors.CARD,
            unfocusedContainerColor = UiColors.CARD,
            disabledContainerColor = Color(0xFFF3F4F6),
            focusedIndicatorColor = Color.Transparent,
            unfocusedIndicatorColor = Color.Transparent,
            disabledIndicatorColor = Color.Transparent,
            cursorColor = UiColors.PRIMARY,
        ),
    )
}

/**
 * 紧凑输入框（会话列表顶行搜索，需求方 2026-12-23）：与相邻 PillButton 同高
 * （高度由调用方用同一 token 传入；BasicTextField 避免 Material3 TextField 56dp 最小高度把搜索框撑高）。
 */
@Composable
fun CompactTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    trailingReserve: Dp = 0.dp,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
) {
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        modifier = modifier,
        enabled = enabled,
        singleLine = true,
        keyboardOptions = keyboardOptions,
        keyboardActions = keyboardActions,
        textStyle = TextStyle(fontSize = 14.sp, color = UiColors.TEXT),
        cursorBrush = SolidColor(UiColors.PRIMARY),
        decorationBox = { innerTextField ->
            Box(
                modifier = Modifier.fillMaxSize().clip(RoundedCornerShape(10.dp)).background(UiColors.CARD)
                    .padding(start = 10.dp, end = 10.dp + trailingReserve),
                contentAlignment = Alignment.CenterStart,
            ) {
                if (value.isEmpty()) {
                    Text(text = placeholder, fontSize = 13.sp, color = UiColors.TEXT_TERTIARY, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                innerTextField()
            }
        },
    )
}

/** 圆角/裁剪小工具。 */
fun Modifier.cardClip(): Modifier = this.clip(RoundedCornerShape(10.dp))

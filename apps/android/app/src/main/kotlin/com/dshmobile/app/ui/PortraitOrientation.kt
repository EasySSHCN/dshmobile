package com.dshmobile.app.ui

import android.content.pm.ActivityInfo
import com.dshmobile.app.model.OrientationLogic

/** 开关值 → ActivityInfo 屏幕方向常量（开=PORTRAIT 锁竖屏；关=UNSPECIFIED 跟随系统可旋转）。 */
fun portraitLockOrientation(lockEnabled: Boolean): Int =
    if (OrientationLogic.orientationRequestFor(lockEnabled) == OrientationLogic.REQUEST_PORTRAIT) {
        ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
    } else {
        ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
    }

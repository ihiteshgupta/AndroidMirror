package com.androidmirror.app

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Path
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.util.Log
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONObject

class InputReceiver : AccessibilityService() {
    private val tag = "InputReceiver"

    companion object {
        @Volatile var instance: InputReceiver? = null
    }

    override fun onServiceConnected() {
        instance = this
        Log.i(tag, "InputReceiver connected")
    }

    override fun onInterrupt() {}
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    private fun realDisplaySize(): Pair<Float, Float> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            bounds.width().toFloat() to bounds.height().toFloat()
        } else {
            @Suppress("DEPRECATION")
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            dm.widthPixels.toFloat() to dm.heightPixels.toFloat()
        }
    }

    fun onInputEvent(json: String) {
        try {
            val obj = JSONObject(json)
            when (obj.getString("type")) {
                "tap" -> {
                    val (w, h) = realDisplaySize()
                    val x = (obj.getDouble("x") * w).toFloat()
                    val y = (obj.getDouble("y") * h).toFloat()
                    Log.i(tag, "tap → ($x, $y)  screen=${w}x${h}")
                    dispatchTap(x, y)
                }
                "swipe" -> {
                    val (w, h) = realDisplaySize()
                    dispatchSwipe(
                        (obj.getDouble("x1") * w).toFloat(),
                        (obj.getDouble("y1") * h).toFloat(),
                        (obj.getDouble("x2") * w).toFloat(),
                        (obj.getDouble("y2") * h).toFloat(),
                        obj.optLong("duration", 300),
                    )
                }
                "longpress" -> {
                    val (w, h) = realDisplaySize()
                    val x = (obj.getDouble("x") * w).toFloat()
                    val y = (obj.getDouble("y") * h).toFloat()
                    Log.i(tag, "longpress → ($x, $y)  screen=${w}x${h}")
                    dispatchLongPress(x, y)
                }
                "text" -> {
                    val char = obj.getString("char")
                    Log.i(tag, "text → \"$char\"")
                    injectText(char)
                }
                "key" -> {
                    val action = obj.optString("action", "")
                    Log.i(tag, "key action=\"$action\"")
                    handleKeyAction(action)
                }
                else -> Log.w(tag, "Unknown input type: $json")
            }
        } catch (e: Exception) {
            Log.e(tag, "Failed to parse input event: $json", e)
        }
    }

    // ── Key actions ──────────────────────────────────────────────────────────

    private fun handleKeyAction(action: String) {
        when (action) {
            "back"       -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home"       -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents"    -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "backspace"  -> deleteLastChar()
            "enter"      -> confirmInFocusedField()
            "dpad_left"  -> moveCursor(forward = false)
            "dpad_right" -> moveCursor(forward = true)
            "dpad_up"    -> moveCursorLine(forward = false)
            "dpad_down"  -> moveCursorLine(forward = true)
            else         -> Log.w(tag, "Unknown key action: $action")
        }
    }

    // ── Text / keyboard helpers ──────────────────────────────────────────────

    private fun currentText(node: AccessibilityNodeInfo): String =
        if (node.isShowingHintText) "" else node.text?.toString() ?: ""

    private fun injectText(char: String) {
        val focused = focusedEditableNode() ?: run {
            Log.w(tag, "injectText: no focused editable field")
            return
        }
        setNodeText(focused, currentText(focused) + char)
    }

    private fun deleteLastChar() {
        val focused = focusedEditableNode() ?: return
        val current = currentText(focused)
        if (current.isNotEmpty()) setNodeText(focused, current.dropLast(1))
    }

    private fun confirmInFocusedField() {
        val focused = focusedEditableNode() ?: return
        setNodeText(focused, "${currentText(focused)}\n")
    }

    private fun moveCursor(forward: Boolean) {
        val focused = focusedEditableNode() ?: return
        val args = Bundle()
        args.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_MOVEMENT_GRANULARITY_INT,
            AccessibilityNodeInfo.MOVEMENT_GRANULARITY_CHARACTER)
        args.putBoolean(AccessibilityNodeInfo.ACTION_ARGUMENT_EXTEND_SELECTION_BOOLEAN, false)
        focused.performAction(
            if (forward) AccessibilityNodeInfo.ACTION_NEXT_AT_MOVEMENT_GRANULARITY
            else         AccessibilityNodeInfo.ACTION_PREVIOUS_AT_MOVEMENT_GRANULARITY,
            args,
        )
    }

    private fun moveCursorLine(forward: Boolean) {
        val focused = focusedEditableNode() ?: return
        val args = Bundle()
        args.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_MOVEMENT_GRANULARITY_INT,
            AccessibilityNodeInfo.MOVEMENT_GRANULARITY_LINE)
        args.putBoolean(AccessibilityNodeInfo.ACTION_ARGUMENT_EXTEND_SELECTION_BOOLEAN, false)
        focused.performAction(
            if (forward) AccessibilityNodeInfo.ACTION_NEXT_AT_MOVEMENT_GRANULARITY
            else         AccessibilityNodeInfo.ACTION_PREVIOUS_AT_MOVEMENT_GRANULARITY,
            args,
        )
    }

    private fun focusedEditableNode(): AccessibilityNodeInfo? {
        val root = rootInActiveWindow ?: return null
        root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?.takeIf { it.isEditable }?.let { return it }
        root.findFocus(AccessibilityNodeInfo.FOCUS_ACCESSIBILITY)
            ?.takeIf { it.isEditable }?.let { return it }
        return findFocusedEditable(root)
    }

    private fun findFocusedEditable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isEditable && node.isFocused) return node
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findFocusedEditable(child)
            if (found != null) return found
        }
        return null
    }

    private fun setNodeText(node: AccessibilityNodeInfo, text: String) {
        val args = Bundle()
        args.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    // ── Gesture dispatch ─────────────────────────────────────────────────────

    private val gestureCallback = object : GestureResultCallback() {
        override fun onCompleted(gestureDescription: GestureDescription) {
            Log.i(tag, "Gesture completed OK")
        }
        override fun onCancelled(gestureDescription: GestureDescription) {
            Log.w(tag, "Gesture CANCELLED — may lack permission or window is secure")
        }
    }

    private fun dispatchTap(x: Float, y: Float) {
        val path = Path().apply { moveTo(x, y) }
        dispatchGesture(
            GestureDescription.Builder()
                .addStroke(GestureDescription.StrokeDescription(path, 0L, 100L))
                .build(),
            gestureCallback,
            Handler(Looper.getMainLooper()),
        )
    }

    private fun dispatchSwipe(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long) {
        val path = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
        dispatchGesture(
            GestureDescription.Builder()
                .addStroke(GestureDescription.StrokeDescription(path, 0L, durationMs))
                .build(),
            gestureCallback,
            Handler(Looper.getMainLooper()),
        )
    }

    private fun dispatchLongPress(x: Float, y: Float) {
        val path = Path().apply { moveTo(x, y) }
        dispatchGesture(
            GestureDescription.Builder()
                .addStroke(GestureDescription.StrokeDescription(path, 0L, 600L))
                .build(),
            gestureCallback,
            Handler(Looper.getMainLooper()),
        )
    }
}

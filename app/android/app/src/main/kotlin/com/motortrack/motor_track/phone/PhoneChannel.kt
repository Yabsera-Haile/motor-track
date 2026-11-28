package com.motortrack.motor_track.phone

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * "Call": opens the phone's dialer with the number filled in (ACTION_DIAL).
 * The person still taps the call button there, so the app needs no
 * CALL_PHONE permission.
 */
class PhoneChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "dial" -> {
                val number = call.argument<String>("number")?.takeIf { it.isNotBlank() }
                    ?: return result.error("no_number", "No phone number", null)
                val intent = Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", number, null))
                try {
                    activity.startActivity(intent)
                    result.success(true)
                } catch (e: ActivityNotFoundException) {
                    result.success(false) // no dialer (a tablet without phone, say)
                }
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        const val NAME = "motor_track/phone"
    }
}

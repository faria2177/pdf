package com.faria2177.pdf_studio

import android.app.Activity
import android.content.pm.PackageManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * App lock helpers: fingerprint / face unlock with the framework BiometricPrompt
 * (Android 9+, no extra library) and FLAG_SECURE (no screenshots, blank preview
 * in the recent-apps list).
 */
class SecurityChannel(private val activity: Activity, messenger: BinaryMessenger) {
    init {
        MethodChannel(messenger, "pdf_studio/security").setMethodCallHandler { call, result ->
            when (call.method) {
                "biometricAvailable" -> result.success(available())
                "authenticate" -> authenticate(call.argument<String>("title") ?: "Unlock PDF Studio", result)
                "setSecure" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    if (on) {
                        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun available(): Boolean {
        if (Build.VERSION.SDK_INT < 28) return false
        if (Build.VERSION.SDK_INT >= 30) {
            val bm = activity.getSystemService(BiometricManager::class.java) ?: return false
            return bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK) == BiometricManager.BIOMETRIC_SUCCESS
        }
        if (Build.VERSION.SDK_INT >= 29) {
            val bm = activity.getSystemService(BiometricManager::class.java) ?: return false
            @Suppress("DEPRECATION")
            return bm.canAuthenticate() == BiometricManager.BIOMETRIC_SUCCESS
        }
        return activity.packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT)
    }

    private fun authenticate(title: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 28) {
            result.success(false)
            return
        }
        var done = false
        fun finish(v: Boolean) {
            if (done) return
            done = true
            result.success(v)
        }
        try {
            val executor = activity.mainExecutor
            val prompt = BiometricPrompt.Builder(activity)
                .setTitle(title)
                .setNegativeButton("Use PIN", executor) { _, _ -> finish(false) }
                .build()
            prompt.authenticate(CancellationSignal(), executor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult?) = finish(true)
                override fun onAuthenticationError(code: Int, msg: CharSequence?) = finish(false)
            })
        } catch (e: Exception) {
            finish(false)
        }
    }
}

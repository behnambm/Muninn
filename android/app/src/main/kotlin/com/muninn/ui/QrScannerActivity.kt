package com.muninn.ui

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Color
import android.os.Bundle
import android.util.Size
import android.view.Gravity
import android.widget.FrameLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.common.InputImage
import com.muninn.noise.QrPairPayload

/**
 * In-app QR scanner. Requests camera permission only when this Activity opens, and decodes the
 * pairing QR entirely on-device via ML Kit (offline, no cloud).
 */
class QrScannerActivity : ComponentActivity() {
    companion object {
        const val EXTRA_MAC_KEY = "mac_key"
        const val EXTRA_INVITATION = "invitation"
    }

    private lateinit var preview: PreviewView
    private lateinit var status: TextView
    private var handled = false

    private val permissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            if (granted) startCamera() else finishWithError("Camera permission is needed to scan the Mac QR code.")
        }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        preview = PreviewView(this)
        status = TextView(this).apply {
            text = "Point the camera at the Mac's QR code"
            textSize = 15f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setBackgroundColor(0xB0000000.toInt())
        }
        val root = FrameLayout(this)
        root.addView(preview, FrameLayout.LayoutParams(-1, -1))
        val lp = FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM)
        root.addView(status, lp)
        setContentView(root)
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            startCamera()
        } else {
            permissionLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    private fun dp(n: Int) = (resources.displayMetrics.density * n + .5f).toInt()

    private fun startCamera() {
        val future = ProcessCameraProvider.getInstance(this)
        future.addListener({
            val provider = future.get()
            val previewUseCase = Preview.Builder().build().also { it.surfaceProvider = preview.surfaceProvider }
            val analysis = ImageAnalysis.Builder()
                .setTargetResolution(Size(1280, 720))
                .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                .build()
            val scanner = BarcodeScanning.getClient()
            analysis.setAnalyzer(ContextCompat.getMainExecutor(this)) { imageProxy ->
                val media = imageProxy.image
                if (media == null) {
                    imageProxy.close()
                    return@setAnalyzer
                }
                val image = InputImage.fromMediaImage(media, imageProxy.imageInfo.rotationDegrees)
                scanner.process(image)
                    .addOnSuccessListener { barcodes ->
                        for (barcode in barcodes) {
                            val text = barcode.rawValue?.trim() ?: continue
                            val payload = QrPairPayload.decode(text)
                            if (payload != null) {
                                if (!handled) {
                                    handled = true
                                    status.text = "Found Muninn Mac — pairing…"
                                    finishWithPairing(payload.first, payload.second)
                                }
                                return@addOnSuccessListener
                            } else {
                                status.text = "Not a Muninn QR code — scan the code shown on your Mac"
                            }
                        }
                    }
                    .addOnFailureListener {
                        status.text = "Camera scan error — try moving closer or relighting the code"
                        Toast.makeText(this, "QR scan failed: ${it.message}", Toast.LENGTH_LONG).show()
                    }
                    .addOnCompleteListener { imageProxy.close() }
            }
            val selector = CameraSelector.DEFAULT_BACK_CAMERA
            runCatching {
                provider.unbindAll()
                provider.bindToLifecycle(this, selector, previewUseCase, analysis)
            }.onFailure { finishWithError("Could not start the camera.") }
        }, ContextCompat.getMainExecutor(this))
    }

    private fun finishWithPairing(macKey: ByteArray, invitation: ByteArray) {
        val intent = intent.putExtra(EXTRA_MAC_KEY, macKey).putExtra(EXTRA_INVITATION, invitation)
        setResult(RESULT_OK, intent)
        finish()
    }

    private fun finishWithError(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_LONG).show()
        setResult(RESULT_CANCELED)
        finish()
    }
}

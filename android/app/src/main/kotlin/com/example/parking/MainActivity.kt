package com.example.parking

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.os.Bundle
import android.os.IBinder
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.iposprinter.iposprinterservice.IPosPrinterService
import com.iposprinter.iposprinterservice.IPosPrinterCallback

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.example.test/printer"
    private val SCANNER_CHANNEL = "com.example.test/scanner"

    private var mIPosPrinterService: IPosPrinterService? = null

    // Printer callback
    private val printerCallback = object : IPosPrinterCallback.Stub() {
        override fun onRunResult(isSuccess: Boolean) {
            println("onRunResult: $isSuccess")
        }

        override fun onReturnString(result: String?) {
            println("onReturnString: $result")
        }
    }

    // Printer service connection
    private val printerServiceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            mIPosPrinterService = IPosPrinterService.Stub.asInterface(service)
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            mIPosPrinterService = null
        }
    }

    // Bound when the app starts, not by a screen: Search prints too, and with no printer every
    // command was dropped without an error, so the app said "printed" and no paper came
    private fun bindPrinter() {
        val intent = Intent().apply {
            setPackage("com.iposprinter.iposprinterservice")
            action = "com.iposprinter.iposprinterservice.IPosPrintService"
        }
        bindService(intent, printerServiceConnection, Context.BIND_AUTO_CREATE)
    }

    // Scanner broadcast receiver
    private val scannerBroadcastReceiver: BroadcastReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == "com.android.scanservice.scan.broadcast" || 
                intent.action == "com.android.action.GETDATA_FROM_UART") {
                val scanData = intent.getStringExtra("scan_data") 
                          ?: intent.getStringExtra("data") 
                          ?: intent.getStringExtra("uart_data")
                
                if (!scanData.isNullOrEmpty()) {
                    flutterEngine?.dartExecutor?.binaryMessenger?.let { messenger ->
                        MethodChannel(messenger, SCANNER_CHANNEL)
                            .invokeMethod("onScanData", scanData.trim())
                    }
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        NetworkProbe.askLocationOnce(this)
        bindPrinter()

        // Register scanner receiver
        val filter = IntentFilter().apply {
            addAction("com.android.scanservice.scan.broadcast")
            addAction("com.android.action.GETDATA_FROM_UART")
            priority = IntentFilter.SYSTEM_HIGH_PRIORITY
        }
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(scannerBroadcastReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(scannerBroadcastReceiver, filter)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NetworkProbe.register(this, flutterEngine)

        // Printer channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                val prints = call.method in setOf(
                    "setPrinterPrintFontSize", "setPrinterPrintAlignment",
                    "printText", "printerPerformPrint", "printQRCode"
                )
                if (prints && mIPosPrinterService == null) {
                    bindPrinter()
                    result.error("PRINTER_NOT_READY", "Printer not connected", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "bindPrinterService" -> {
                        if (mIPosPrinterService == null) bindPrinter()
                        result.success(null)
                    }
                    "initializePrinter" -> {
                        mIPosPrinterService?.printerInit(printerCallback)
                        result.success(null)
                    }
                    "getPrinterStatus" -> {
                        val status = mIPosPrinterService?.getPrinterStatus() ?: -1
                        result.success(status)
                    }
                    "setPrinterPrintFontSize" -> {
                        val fontSize = call.argument<Int>("fontSize") ?: 24
                        mIPosPrinterService?.setPrinterPrintFontSize(fontSize, printerCallback)
                        result.success(null)
                    }
                    "setPrinterPrintAlignment" -> {
                        val alignment = call.argument<Int>("alignment") ?: 1
                        mIPosPrinterService?.setPrinterPrintAlignment(alignment, printerCallback)
                        result.success(null)
                    }
                    "printText" -> {
                        val text = call.argument<String>("text") ?: ""
                        mIPosPrinterService?.printText(text, printerCallback)
                        result.success(null)
                    }
                    "printerPerformPrint" -> {
                        val feedLines = call.argument<Int>("feedLines") ?: 0
                        mIPosPrinterService?.printerPerformPrint(feedLines, printerCallback)
                        result.success(null)
                    }
                    "printQRCode" -> {
                        val data = call.argument<String>("data") ?: ""
                        val moduleSize = call.argument<Int>("moduleSize") ?: 6
                        val errorCorrectionLevel = call.argument<Int>("errorCorrectionLevel") ?: 1
                        mIPosPrinterService?.printQRCode(
                            data,
                            moduleSize,
                            errorCorrectionLevel,
                            printerCallback
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("PRINTER_ERROR", "Printer operation failed", e.toString())
            }
        }

        // Scanner channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCANNER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startScanner" -> {
                    sendBroadcast(Intent("com.android.scanservice.start"))
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        try {
            unregisterReceiver(scannerBroadcastReceiver)
            unbindService(printerServiceConnection)
        } catch (e: Exception) {
            // Handle cases where receiver wasn't registered or service wasn't bound
        }
    }
}
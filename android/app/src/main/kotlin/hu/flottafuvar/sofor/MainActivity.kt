package hu.flottafuvar.sofor

import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // A készülék saját azonosítója (ANDROID_ID): újratelepítés után is ugyanaz, csak
    // gyári visszaállításkor változik. Ebből látja a szerver, melyik készülékről jön a kérés.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hu.flottafuvar.sofor/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "androidId") {
                    result.success(Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID))
                } else {
                    result.notImplemented()
                }
            }
    }
}

package com.fyp.fitness_app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.android.gms.wearable.MessageClient
import com.google.android.gms.wearable.MessageEvent
import com.google.android.gms.wearable.Wearable
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel

/**
 * Bridges live heart-rate messages coming from the paired Wear OS watch
 * (over the Google Play Services Data Layer) into a Flutter [EventChannel].
 *
 * The watch's foreground service sends each BPM reading as a UTF-8 string on
 * the path "/heart_rate". While a Flutter widget is subscribed to the
 * "com.fyp.fitness_app/heartrate" event channel, we register a
 * [MessageClient.OnMessageReceivedListener], parse the integer, and push it to
 * the Dart side. The listener is removed again as soon as Dart cancels, so we
 * only hold the Wearable listener while something is actually watching.
 */
class HeartRatePlugin :
    FlutterPlugin,
    EventChannel.StreamHandler,
    MessageClient.OnMessageReceivedListener {

    private lateinit var eventChannel: EventChannel
    private lateinit var messageClient: MessageClient
    private var eventSink: EventChannel.EventSink? = null

    // EventSink methods must be invoked on the main/UI thread; onMessageReceived
    // arrives on a binder thread, so we hop back to main here.
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context: Context = binding.applicationContext
        messageClient = Wearable.getMessageClient(context)
        eventChannel = EventChannel(binding.binaryMessenger, CHANNEL)
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        eventChannel.setStreamHandler(null)
    }

    // ---- EventChannel.StreamHandler -----------------------------------------

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        messageClient.addListener(this)
        Log.d(TAG, "Listening for watch heart-rate messages")
    }

    override fun onCancel(arguments: Any?) {
        messageClient.removeListener(this)
        eventSink = null
        Log.d(TAG, "Stopped listening for watch heart-rate messages")
    }

    // ---- MessageClient.OnMessageReceivedListener ----------------------------

    override fun onMessageReceived(event: MessageEvent) {
        if (event.path != HR_PATH) return
        val bpm = String(event.data).trim().toIntOrNull() ?: return
        mainHandler.post { eventSink?.success(bpm) }
    }

    companion object {
        private const val TAG = "HeartRatePlugin"
        private const val CHANNEL = "com.fyp.fitness_app/heartrate"
        private const val HR_PATH = "/heart_rate"
    }
}

package dev.baocode.bao_screen

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.BinaryCodec
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.view.TextureRegistry
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Android native Flutter plugin for `bao_screen`.
 *
 * Android acts as a viewer-only client: it decodes Annex-B H.264 frames using
 * [android.media.MediaCodec] directly onto a Flutter [TextureRegistry.SurfaceProducer].
 * Host capture/input methods return graceful unsupported responses.
 */
class BaoScreenPlugin : FlutterPlugin, MethodCallHandler {
    private var controlChannel: MethodChannel? = null
    private var decodeChannel: BasicMessageChannel<ByteBuffer>? = null
    private var textureRegistry: TextureRegistry? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val nextViewerId = AtomicInteger(1)
    private val viewers = ConcurrentHashMap<Int, H264SurfaceDecoder>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        textureRegistry = binding.textureRegistry

        val control = MethodChannel(binding.binaryMessenger, CONTROL_CHANNEL)
        control.setMethodCallHandler(this)
        controlChannel = control

        val decode = BasicMessageChannel(
            binding.binaryMessenger,
            DECODE_FRAME_CHANNEL,
            BinaryCodec.INSTANCE,
        )
        decode.setMessageHandler { message, reply ->
            if (message != null) {
                handleDecodeFrame(message)
            }
            reply.reply(null)
        }
        decodeChannel = decode
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        controlChannel?.setMethodCallHandler(null)
        controlChannel = null
        mainHandler.removeCallbacksAndMessages(null)

        decodeChannel?.setMessageHandler(null)
        decodeChannel = null

        val snapshot = viewers.values.toList()
        viewers.clear()
        for (decoder in snapshot) {
            decoder.dispose()
        }

        textureRegistry = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "createViewer" -> {
                val registry = textureRegistry
                if (registry == null) {
                    result.error("DETACHED", "BaoScreenPlugin is not attached to a FlutterEngine", null)
                    return
                }
                try {
                    val viewerId = nextViewerId.getAndIncrement()
                    val decoder = H264SurfaceDecoder(
                        viewerId = viewerId,
                        textureRegistry = registry,
                        onNeedIdr = { emitNeedIdr(viewerId) },
                    )
                    viewers[viewerId] = decoder
                    result.success(
                        mapOf(
                            "viewerId" to viewerId,
                            "textureId" to decoder.textureId,
                        )
                    )
                } catch (t: Throwable) {
                    result.error("CREATE_VIEWER_FAILED", t.message ?: "Failed to create viewer", null)
                }
            }

            "disposeViewer" -> {
                val viewerId = when (val args = call.arguments) {
                    is Map<*, *> -> (args["viewerId"] as? Number)?.toInt()
                    is Number -> args.toInt()
                    else -> null
                }
                if (viewerId != null) {
                    viewers.remove(viewerId)?.dispose()
                }
                result.success(null)
            }

            // Host methods: Android is viewer-only.
            "checkPermissions", "requestPermissions" -> {
                result.success(
                    mapOf(
                        "screen" to false,
                        "input" to false,
                        "platform" to "android",
                    )
                )
            }

            "openPermissionSettings" -> {
                result.success(false)
            }

            "listDisplays" -> {
                result.success(emptyList<Map<String, Any>>())
            }

            "startCapture" -> {
                result.success(
                    mapOf(
                        "ok" to false,
                        "width" to 0,
                        "height" to 0,
                        "error" to "unsupported",
                    )
                )
            }

            "updateCapture" -> {
                result.success(false)
            }

            "stopCapture" -> {
                result.success(null)
            }

            "injectInput" -> {
                result.success(false)
            }

            "readClipboard" -> {
                result.success(null)
            }

            "writeClipboard" -> {
                result.success(false)
            }

            else -> {
                result.notImplemented()
            }
        }
    }

    private fun handleDecodeFrame(message: ByteBuffer) {
        val packet = AnnexBParser.parseDecodeFrame(message) ?: return
        viewers[packet.viewerId]?.enqueueFrame(packet)
    }

    private fun emitNeedIdr(viewerId: Int) {
        mainHandler.post {
            controlChannel?.invokeMethod(
                "onDecodeEvent",
                mapOf(
                    "viewerId" to viewerId,
                    "type" to "needIdr",
                ),
            )
        }
    }

    companion object {
        private const val CONTROL_CHANNEL = "dev.baocode.bao_screen/control"
        private const val DECODE_FRAME_CHANNEL = "dev.baocode.bao_screen/decode_frame"
    }
}

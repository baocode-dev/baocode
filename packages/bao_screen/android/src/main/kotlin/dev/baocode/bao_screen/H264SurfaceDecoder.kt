package dev.baocode.bao_screen

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import io.flutter.view.TextureRegistry
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * H.264 decoder rendering directly into a Flutter [TextureRegistry.SurfaceProducer]
 * with zero CPU frame copies, falling back to system software decoders when the
 * default hardware codec fails to configure or start.
 *
 * All [MediaCodec] operations execute strictly on a dedicated [HandlerThread] so the
 * Android UI thread is never blocked. Resolution/parameter switches recreate only the
 * underlying [MediaCodec] onto the same [SurfaceProducer], preserving [textureId] with
 * zero UI flicker.
 */
internal class H264SurfaceDecoder(
    val viewerId: Int,
    textureRegistry: TextureRegistry,
    private val onNeedIdr: (() -> Unit)? = null,
) {
    private val surfaceProducer: TextureRegistry.SurfaceProducer =
        textureRegistry.createSurfaceProducer()

    val textureId: Long = surfaceProducer.id()

    private val handlerThread: HandlerThread =
        HandlerThread("bao_screen_dec_$viewerId").apply { start() }
    private val decoderHandler: Handler = Handler(handlerThread.looper)

    private val disposedFlag = AtomicBoolean(false)

    @Volatile
    private var surfaceAvailable: Boolean = true

    private val queueLock = Any()
    private val frameQueue = ArrayDeque<DecodedFramePacket>()
    private val drainScheduled = AtomicBoolean(false)
    private var droppedWhileFull: Boolean = false

    // Accessed exclusively on [handlerThread].
    private var codec: MediaCodec? = null
    private var preferSoftwareDecoder: Boolean = false
    private var configuredWidth: Int = 0
    private var configuredHeight: Int = 0
    private var configuredSps: ByteArray? = null
    private var configuredPps: ByteArray? = null
    private var cachedSps: ByteArray? = null
    private var cachedPps: ByteArray? = null
    private var awaitingKeyframe: Boolean = true
    private var lastPtsUs: Long = -1L
    private var pendingOutputFrames: Int = 0
    private var delayedDrainAttempts: Int = 0
    private val bufferInfo = MediaCodec.BufferInfo()

    private val surfaceCallback = object : TextureRegistry.SurfaceProducer.Callback {
        override fun onSurfaceAvailable() {
            if (disposedFlag.get()) {
                return
            }
            surfaceAvailable = true
            decoderHandler.post {
                awaitingKeyframe = true
            }
        }

        override fun onSurfaceCleanup() {
            surfaceAvailable = false
            clearPendingFrames()
            if (disposedFlag.get()) {
                return
            }
            runOnDecoderThreadSync(SURFACE_CLEANUP_TIMEOUT_MS) {
                decoderHandler.removeCallbacks(delayedOutputDrainTask)
                releaseCodecOnDecoderThread()
                awaitingKeyframe = true
            }
        }
    }

    private val drainQueueTask = Runnable {
        while (!disposedFlag.get()) {
            val packet = synchronized(queueLock) {
                if (frameQueue.isEmpty()) {
                    drainScheduled.set(false)
                    null
                } else {
                    frameQueue.removeFirst()
                }
            } ?: break
            processFrameOnDecoderThread(packet)
        }
    }

    private val delayedOutputDrainTask = object : Runnable {
        override fun run() {
            if (disposedFlag.get() || !surfaceAvailable) {
                return
            }
            val activeCodec = codec ?: return
            try {
                val rendered = drainOutputsOnDecoderThread(activeCodec, initialTimeoutUs = 0L)
                if (rendered > 0) {
                    pendingOutputFrames = maxOf(0, pendingOutputFrames - rendered)
                }
                if (pendingOutputFrames > 0 && delayedDrainAttempts < MAX_DELAYED_DRAIN_ATTEMPTS) {
                    delayedDrainAttempts++
                    decoderHandler.postDelayed(this, DELAYED_DRAIN_INTERVAL_MS)
                } else {
                    delayedDrainAttempts = 0
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Delayed output drain failed for viewer=$viewerId: ${t.message}")
                releaseCodecOnDecoderThread()
                awaitingKeyframe = true
            }
        }
    }

    init {
        surfaceProducer.setCallback(surfaceCallback)
    }

    /**
     * Enqueues a copied H.264 frame packet from the Flutter platform thread.
     * Never blocks the caller.
     */
    fun enqueueFrame(packet: DecodedFramePacket) {
        if (disposedFlag.get() || !surfaceAvailable) {
            return
        }
        var shouldEmitNeedIdr = false
        val shouldSchedule = synchronized(queueLock) {
            if (disposedFlag.get() || !surfaceAvailable) {
                false
            } else if (packet.isIdrFlag) {
                // Fresh keyframe supersedes all older queued frames and resets drop gating.
                frameQueue.clear()
                droppedWhileFull = false
                frameQueue.addLast(packet)
                drainScheduled.compareAndSet(false, true)
            } else if (droppedWhileFull) {
                false
            } else if (frameQueue.size >= MAX_PENDING_FRAMES) {
                droppedWhileFull = true
                shouldEmitNeedIdr = true
                false
            } else {
                frameQueue.addLast(packet)
                drainScheduled.compareAndSet(false, true)
            }
        }
        if (shouldEmitNeedIdr) {
            onNeedIdr?.invoke()
        }
        if (shouldSchedule) {
            decoderHandler.post(drainQueueTask)
        }
    }

    /**
     * Releases MediaCodec, stops the decoder thread, and releases the Flutter [SurfaceProducer].
     * Idempotent; safe to call multiple times.
     */
    fun dispose() {
        if (!disposedFlag.compareAndSet(false, true)) {
            return
        }
        surfaceAvailable = false
        try {
            surfaceProducer.setCallback(null)
        } catch (_: Throwable) {
            // Ignore cleanup errors during engine teardown.
        }
        clearPendingFrames()

        runOnDecoderThreadSync(DISPOSE_TIMEOUT_MS) {
            decoderHandler.removeCallbacks(delayedOutputDrainTask)
            decoderHandler.removeCallbacks(drainQueueTask)
            releaseCodecOnDecoderThread()
            cachedSps = null
            cachedPps = null
        }

        handlerThread.quitSafely()

        try {
            surfaceProducer.release()
        } catch (_: Throwable) {
            // Ignore cleanup errors during engine teardown.
        }
    }

    private fun clearPendingFrames() {
        synchronized(queueLock) {
            frameQueue.clear()
            droppedWhileFull = false
        }
    }

    private fun runOnDecoderThreadSync(timeoutMs: Long, block: () -> Unit) {
        if (Thread.currentThread() === handlerThread) {
            block()
            return
        }
        val latch = CountDownLatch(1)
        val posted = decoderHandler.post {
            try {
                block()
            } finally {
                latch.countDown()
            }
        }
        if (posted) {
            try {
                latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }

    private fun processFrameOnDecoderThread(packet: DecodedFramePacket) {
        decoderHandler.removeCallbacks(delayedOutputDrainTask)
        delayedDrainAttempts = 0

        if (disposedFlag.get() || !surfaceAvailable) {
            return
        }

        val info = AnnexBParser.inspect(packet.nalBytes)
        if (info.sps != null) {
            cachedSps = info.sps
        }
        if (info.pps != null) {
            cachedPps = info.pps
        }

        val isIdr = packet.isIdrFlag || info.hasIdr

        // Parameter-set-only packet (e.g. standalone SPS/PPS): cached above, wait for VCL slice.
        if (!info.hasVcl) {
            return
        }

        val width = packet.width
        val height = packet.height
        if (width <= 0 || height <= 0) {
            return
        }

        val spsChanged = info.sps != null && !info.sps.contentEquals(configuredSps)
        val ppsChanged = info.pps != null && !info.pps.contentEquals(configuredPps)
        val sizeChanged = width != configuredWidth || height != configuredHeight
        val needsReconfigure = codec == null || sizeChanged || spsChanged || ppsChanged

        if (needsReconfigure) {
            if (!isIdr) {
                awaitingKeyframe = true
                return
            }
            val sps = info.sps ?: cachedSps
            val pps = info.pps ?: cachedPps
            if (sps == null || pps == null) {
                awaitingKeyframe = true
                return
            }
            if (!reconfigureCodecOnDecoderThread(width, height, sps, pps)) {
                awaitingKeyframe = true
                return
            }
        } else if (awaitingKeyframe) {
            if (!isIdr) {
                return
            }
        }

        val activeCodec = codec ?: return
        try {
            var inputIndex = activeCodec.dequeueInputBuffer(INPUT_TIMEOUT_US)
            if (inputIndex < 0) {
                // Hardware decoders can stall input allocation until output buffers are drained.
                val drained = drainOutputsOnDecoderThread(activeCodec, initialTimeoutUs = 0L)
                if (drained > 0) {
                    pendingOutputFrames = maxOf(0, pendingOutputFrames - drained)
                }
                inputIndex = activeCodec.dequeueInputBuffer(INPUT_TIMEOUT_US)
            }
            if (inputIndex < 0) {
                if (!isIdr) {
                    awaitingKeyframe = true
                }
                return
            }

            val inputBuffer = activeCodec.getInputBuffer(inputIndex)
            val ptsUs = nextMonotonicPtsUs(packet.tsMs)
            if (inputBuffer == null || inputBuffer.capacity() < packet.nalBytes.size) {
                activeCodec.queueInputBuffer(inputIndex, 0, 0, ptsUs, 0)
                awaitingKeyframe = true
                Log.w(
                    TAG,
                    "Input buffer too small for viewer=$viewerId " +
                        "(cap=${inputBuffer?.capacity() ?: 0}, len=${packet.nalBytes.size})"
                )
                return
            }

            inputBuffer.clear()
            inputBuffer.put(packet.nalBytes)

            val codecFlags = if (isIdr) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
            activeCodec.queueInputBuffer(inputIndex, 0, packet.nalBytes.size, ptsUs, codecFlags)

            if (isIdr) {
                awaitingKeyframe = false
            }
            pendingOutputFrames++

            val rendered = drainOutputsOnDecoderThread(
                activeCodec,
                initialTimeoutUs = OUTPUT_INITIAL_TIMEOUT_US,
            )
            if (rendered > 0) {
                pendingOutputFrames = maxOf(0, pendingOutputFrames - rendered)
            }
            if (pendingOutputFrames > 0) {
                delayedDrainAttempts = 0
                decoderHandler.postDelayed(delayedOutputDrainTask, DELAYED_DRAIN_INTERVAL_MS)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "MediaCodec decode error for viewer=$viewerId: ${t.message}")
            releaseCodecOnDecoderThread()
            awaitingKeyframe = true
        }
    }

    private fun reconfigureCodecOnDecoderThread(
        width: Int,
        height: Int,
        sps: ByteArray,
        pps: ByteArray,
    ): Boolean {
        // Detach previous MediaCodec before resizing SurfaceProducer so the old Surface is freed.
        releaseCodecOnDecoderThread()

        if (disposedFlag.get() || !surfaceAvailable) {
            return false
        }

        return try {
            surfaceProducer.setSize(width, height)
            if (acquireValidSurface() == null) {
                return false
            }
            val failedNoLowLatencyNames = mutableSetOf<String>()
            var usedSoftwareFallback = false
            var activeCodecName = "unknown"
            var newCodec: MediaCodec? = null
            val tryDefaultFirst = !preferSoftwareDecoder

            if (tryDefaultFirst) {
                newCodec = createConfigureAndStartDefaultCodec(
                    width = width,
                    height = height,
                    sps = sps,
                    pps = pps,
                    failedNoLowLatencyNames = failedNoLowLatencyNames,
                )
                if (newCodec != null) {
                    activeCodecName = resolveCodecName(newCodec, "default")
                }
            }

            val fallbackNames = softwareDecoderCandidates(Build.VERSION.SDK_INT)
            if (newCodec == null) {
                for (swName in fallbackNames) {
                    if (disposedFlag.get() || !surfaceAvailable) {
                        return false
                    }
                    if (failedNoLowLatencyNames.contains(swName)) {
                        continue
                    }
                    val surface = acquireValidSurface() ?: return false
                    val candidate = createConfigureAndStartCodec(
                        codecName = swName,
                        width = width,
                        height = height,
                        sps = sps,
                        pps = pps,
                        surface = surface,
                        lowLatency = false,
                        failedNoLowLatencyNames = failedNoLowLatencyNames,
                    )
                    if (candidate != null) {
                        newCodec = candidate
                        usedSoftwareFallback = true
                        activeCodecName = resolveCodecName(candidate, swName)
                        break
                    }
                }
            }

            if (newCodec == null && !tryDefaultFirst) {
                // All software candidates failed; clear preference so this and later keyframes retry default.
                preferSoftwareDecoder = false
                if (!disposedFlag.get() && surfaceAvailable) {
                    Log.i(
                        TAG,
                        "All software MediaCodec candidates failed (${width}x$height) " +
                            "for viewer=$viewerId; retrying default decoder"
                    )
                    newCodec = createConfigureAndStartDefaultCodec(
                        width = width,
                        height = height,
                        sps = sps,
                        pps = pps,
                        failedNoLowLatencyNames = failedNoLowLatencyNames,
                    )
                    if (newCodec != null) {
                        activeCodecName = resolveCodecName(newCodec, "default")
                    }
                }
            }

            val startedCodec = newCodec ?: run {
                preferSoftwareDecoder = false
                Log.w(
                    TAG,
                    "No usable H.264 MediaCodec (${width}x$height) for viewer=$viewerId " +
                        "(softwareCandidates=$fallbackNames)"
                )
                return false
            }

            if (usedSoftwareFallback && !preferSoftwareDecoder) {
                preferSoftwareDecoder = true
                Log.i(
                    TAG,
                    "Fell back to software MediaCodec $activeCodecName (${width}x$height) " +
                        "for viewer=$viewerId"
                )
            } else {
                Log.i(
                    TAG,
                    "Started MediaCodec $activeCodecName (${width}x$height, " +
                        "software=$usedSoftwareFallback) for viewer=$viewerId"
                )
            }

            codec = startedCodec
            configuredWidth = width
            configuredHeight = height
            configuredSps = sps.copyOf()
            configuredPps = pps.copyOf()
            pendingOutputFrames = 0
            delayedDrainAttempts = 0
            true
        } catch (t: Throwable) {
            Log.w(TAG, "Failed to start MediaCodec (${width}x$height) for viewer=$viewerId: ${t.message}")
            releaseCodecOnDecoderThread()
            false
        }
    }

    private fun acquireValidSurface(): Surface? {
        var surface: Surface? = surfaceProducer.surface
        if (surface == null || !surface.isValid) {
            surface = surfaceProducer.forcedNewSurface
        }
        if (surface == null || !surface.isValid) {
            Log.w(TAG, "SurfaceProducer returned invalid Surface for viewer=$viewerId")
            return null
        }
        return surface
    }

    private fun createConfigureAndStartDefaultCodec(
        width: Int,
        height: Int,
        sps: ByteArray,
        pps: ByteArray,
        failedNoLowLatencyNames: MutableSet<String>,
    ): MediaCodec? {
        var surface = acquireValidSurface() ?: return null
        val requestLowLatency = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        var result: MediaCodec? = null
        if (requestLowLatency) {
            result = createConfigureAndStartCodec(
                codecName = null,
                width = width,
                height = height,
                sps = sps,
                pps = pps,
                surface = surface,
                lowLatency = true,
                failedNoLowLatencyNames = failedNoLowLatencyNames,
            )
        }
        if (result == null && !disposedFlag.get() && surfaceAvailable) {
            // Retry without KEY_LOW_LATENCY for OEM decoders that reject it during configure() or start().
            surface = acquireValidSurface() ?: return null
            result = createConfigureAndStartCodec(
                codecName = null,
                width = width,
                height = height,
                sps = sps,
                pps = pps,
                surface = surface,
                lowLatency = false,
                failedNoLowLatencyNames = failedNoLowLatencyNames,
            )
        }
        return result
    }

    private fun createConfigureAndStartCodec(
        codecName: String?,
        width: Int,
        height: Int,
        sps: ByteArray,
        pps: ByteArray,
        surface: Surface,
        lowLatency: Boolean,
        failedNoLowLatencyNames: MutableSet<String>,
    ): MediaCodec? {
        var candidate: MediaCodec? = null
        var resolvedName = codecName ?: "default"
        var stage = "create"
        return try {
            val created = if (codecName != null) {
                MediaCodec.createByCodecName(codecName)
            } else {
                MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            }
            candidate = created
            resolvedName = resolveCodecName(created, resolvedName)

            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
            format.setByteBuffer("csd-0", ByteBuffer.wrap(sps.copyOf()))
            format.setByteBuffer("csd-1", ByteBuffer.wrap(pps.copyOf()))
            if (lowLatency && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                try {
                    format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                } catch (_: Throwable) {
                    // OEM quirk: ignore unsupported key.
                }
            }

            stage = "configure"
            created.configure(format, surface, null, 0)

            stage = "start"
            created.start()

            created
        } catch (t: Throwable) {
            if (!lowLatency && resolvedName != "default") {
                failedNoLowLatencyNames.add(resolvedName)
            }
            Log.w(
                TAG,
                "MediaCodec $stage failed (codec=$resolvedName, ${width}x$height, " +
                    "lowLatency=$lowLatency) for viewer=$viewerId: ${t.message}"
            )
            safeReleaseCodec(candidate)
            null
        }
    }

    private fun drainOutputsOnDecoderThread(
        activeCodec: MediaCodec,
        initialTimeoutUs: Long,
    ): Int {
        var renderedCount = 0
        var timeoutUs = initialTimeoutUs
        while (!disposedFlag.get() && surfaceAvailable) {
            val outIndex = activeCodec.dequeueOutputBuffer(bufferInfo, timeoutUs)
            timeoutUs = 0L
            when {
                outIndex >= 0 -> {
                    // Render directly to SurfaceProducer GPU Surface with zero CPU copy.
                    activeCodec.releaseOutputBuffer(outIndex, true)
                    renderedCount++
                }
                outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    // Output format updated (e.g. decoder crop rect); continue draining.
                    activeCodec.outputFormat
                }
                outIndex == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    break
                }
                else -> {
                    // Deprecated INFO_OUTPUT_BUFFERS_CHANGED or unknown code; continue.
                }
            }
        }
        return renderedCount
    }

    private fun releaseCodecOnDecoderThread() {
        val activeCodec = codec
        codec = null
        configuredWidth = 0
        configuredHeight = 0
        configuredSps = null
        configuredPps = null
        pendingOutputFrames = 0
        delayedDrainAttempts = 0
        safeReleaseCodec(activeCodec)
    }

    private fun resolveCodecName(target: MediaCodec, fallback: String): String =
        try {
            val name: String? = target.name
            if (!name.isNullOrBlank()) name else fallback
        } catch (_: Throwable) {
            fallback
        }

    private fun safeReleaseCodec(target: MediaCodec?) {
        if (target == null) {
            return
        }
        try {
            target.stop()
        } catch (_: Throwable) {
            // Codec may already be in uninitialized/error state.
        }
        try {
            target.release()
        } catch (_: Throwable) {
            // Ignore release errors.
        }
    }

    private fun nextMonotonicPtsUs(tsMs: Long): Long {
        val rawUs = tsMs * 1_000L
        val next = if (rawUs > lastPtsUs) rawUs else lastPtsUs + 1_000L
        lastPtsUs = next
        return next
    }

    companion object {
        private const val TAG = "BaoScreenDecoder"
        private const val MAX_PENDING_FRAMES = 30
        private const val INPUT_TIMEOUT_US = 10_000L
        private const val OUTPUT_INITIAL_TIMEOUT_US = 2_000L
        private const val DELAYED_DRAIN_INTERVAL_MS = 8L
        private const val MAX_DELAYED_DRAIN_ATTEMPTS = 10
        private const val SURFACE_CLEANUP_TIMEOUT_MS = 500L
        private const val DISPOSE_TIMEOUT_MS = 500L
        private const val SOFTWARE_DECODER_C2 = "c2.android.avc.decoder"
        private const val SOFTWARE_DECODER_OMX = "OMX.google.h264.decoder"

        internal fun softwareDecoderCandidates(sdkInt: Int): List<String> =
            if (sdkInt >= Build.VERSION_CODES.Q) {
                listOf(SOFTWARE_DECODER_C2, SOFTWARE_DECODER_OMX)
            } else {
                listOf(SOFTWARE_DECODER_OMX, SOFTWARE_DECODER_C2)
            }
    }
}

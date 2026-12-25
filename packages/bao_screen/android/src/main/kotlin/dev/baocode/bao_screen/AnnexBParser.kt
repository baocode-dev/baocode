package dev.baocode.bao_screen

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class DecodedFramePacket(
    val viewerId: Int,
    val flags: Int,
    val width: Int,
    val height: Int,
    val tsMs: Long,
    val nalBytes: ByteArray,
) {
    val isIdrFlag: Boolean
        get() = (flags and FLAG_IDR) != 0

    val hasSpsPpsFlag: Boolean
        get() = (flags and FLAG_HAS_SPS_PPS) != 0

    companion object {
        const val HEADER_SIZE = 13
        const val FLAG_IDR = 0x01
        const val FLAG_HAS_SPS_PPS = 0x02
    }
}

internal data class AnnexBInspectResult(
    val sps: ByteArray?,
    val pps: ByteArray?,
    val hasIdr: Boolean,
    val hasVcl: Boolean,
)

internal object AnnexBParser {
    private const val NAL_TYPE_NON_IDR_SLICE = 1
    private const val NAL_TYPE_DPA_SLICE = 2
    private const val NAL_TYPE_DPB_SLICE = 3
    private const val NAL_TYPE_DPC_SLICE = 4
    private const val NAL_TYPE_IDR_SLICE = 5
    private const val NAL_TYPE_SPS = 7
    private const val NAL_TYPE_PPS = 8

    /**
     * Parses a `dev.baocode.bao_screen/decode_frame` binary payload into a
     * copied [DecodedFramePacket].
     *
     * Little-endian layout:
     * `[viewerId:u32][flags:u8][width:u16][height:u16][tsMs:u32][annexBH264Bytes...]`
     *
     * Copies the NAL bytes synchronously so direct [ByteBuffer] backing memory
     * can be safely released immediately after the platform channel callback returns.
     */
    fun parseDecodeFrame(message: ByteBuffer): DecodedFramePacket? {
        val buf = message.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        if (buf.remaining() <= DecodedFramePacket.HEADER_SIZE) {
            return null
        }

        val viewerId = buf.int
        val flags = buf.get().toInt() and 0xFF
        val width = buf.short.toInt() and 0xFFFF
        val height = buf.short.toInt() and 0xFFFF
        val tsMs = buf.int.toLong() and 0xFFFFFFFFL

        val nalLen = buf.remaining()
        if (nalLen <= 0) {
            return null
        }

        val nalBytes = ByteArray(nalLen)
        buf.get(nalBytes)

        return DecodedFramePacket(
            viewerId = viewerId,
            flags = flags,
            width = width,
            height = height,
            tsMs = tsMs,
            nalBytes = nalBytes,
        )
    }

    /**
     * Scans an Annex-B H.264 stream (supporting both 4-byte `00 00 00 01` and
     * 3-byte `00 00 01` start codes) and extracts normalized 4-byte Annex-B
     * SPS (NAL type 7) and PPS (NAL type 8) parameter sets along with IDR/VCL flags.
     */
    fun inspect(data: ByteArray): AnnexBInspectResult {
        var sps: ByteArray? = null
        var pps: ByteArray? = null
        var hasIdr = false
        var hasVcl = false

        val len = data.size
        var i = 0
        var nalBodyStart = -1

        while (i < len) {
            val startCodeLen = matchStartCode(data, i, len)
            if (startCodeLen > 0) {
                if (nalBodyStart >= 0 && i > nalBodyStart) {
                    val nalEnd = trimTrailingZeroPadding(data, nalBodyStart, i)
                    if (nalEnd > nalBodyStart) {
                        when (data[nalBodyStart].toInt() and 0x1F) {
                            NAL_TYPE_SPS -> sps = buildAnnexBNal(data, nalBodyStart, nalEnd)
                            NAL_TYPE_PPS -> pps = buildAnnexBNal(data, nalBodyStart, nalEnd)
                            NAL_TYPE_IDR_SLICE -> {
                                hasIdr = true
                                hasVcl = true
                            }
                            NAL_TYPE_NON_IDR_SLICE,
                            NAL_TYPE_DPA_SLICE,
                            NAL_TYPE_DPB_SLICE,
                            NAL_TYPE_DPC_SLICE -> hasVcl = true
                        }
                    }
                }
                i += startCodeLen
                nalBodyStart = i
            } else {
                i++
            }
        }

        if (nalBodyStart >= 0 && len > nalBodyStart) {
            val nalEnd = trimTrailingZeroPadding(data, nalBodyStart, len)
            if (nalEnd > nalBodyStart) {
                when (data[nalBodyStart].toInt() and 0x1F) {
                    NAL_TYPE_SPS -> sps = buildAnnexBNal(data, nalBodyStart, nalEnd)
                    NAL_TYPE_PPS -> pps = buildAnnexBNal(data, nalBodyStart, nalEnd)
                    NAL_TYPE_IDR_SLICE -> {
                        hasIdr = true
                        hasVcl = true
                    }
                    NAL_TYPE_NON_IDR_SLICE,
                    NAL_TYPE_DPA_SLICE,
                    NAL_TYPE_DPB_SLICE,
                    NAL_TYPE_DPC_SLICE -> hasVcl = true
                }
            }
        }

        return AnnexBInspectResult(
            sps = sps,
            pps = pps,
            hasIdr = hasIdr,
            hasVcl = hasVcl,
        )
    }

    private fun matchStartCode(data: ByteArray, pos: Int, len: Int): Int {
        if (pos + 3 < len &&
            data[pos].toInt() == 0 &&
            data[pos + 1].toInt() == 0 &&
            data[pos + 2].toInt() == 0 &&
            data[pos + 3].toInt() == 1
        ) {
            return 4
        }
        if (pos + 2 < len &&
            data[pos].toInt() == 0 &&
            data[pos + 1].toInt() == 0 &&
            data[pos + 2].toInt() == 1
        ) {
            return 3
        }
        return 0
    }

    private fun trimTrailingZeroPadding(data: ByteArray, start: Int, end: Int): Int {
        var trimmed = end
        while (trimmed > start && data[trimmed - 1].toInt() == 0) {
            trimmed--
        }
        return trimmed
    }

    private fun buildAnnexBNal(data: ByteArray, bodyStart: Int, bodyEnd: Int): ByteArray {
        val bodyLen = bodyEnd - bodyStart
        val out = ByteArray(4 + bodyLen)
        out[0] = 0
        out[1] = 0
        out[2] = 0
        out[3] = 1
        System.arraycopy(data, bodyStart, out, 4, bodyLen)
        return out
    }
}

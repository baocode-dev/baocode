package dev.baocode.bao_screen

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class AnnexBParserTest {

    @Test
    fun parseDecodeFrameReadsLittleEndianHeaderAndCopiesPayload() {
        val nal = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x65, 0x88.toByte(), 0x84.toByte())
        val buf = ByteBuffer.allocateDirect(DecodedFramePacket.HEADER_SIZE + nal.size)
            .order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(7)
        buf.put((DecodedFramePacket.FLAG_IDR or DecodedFramePacket.FLAG_HAS_SPS_PPS).toByte())
        buf.putShort(1920.toShort())
        buf.putShort(1080.toShort())
        buf.putInt(0x01020304)
        buf.put(nal)
        buf.flip()

        val parsed = AnnexBParser.parseDecodeFrame(buf)
        assertNotNull(parsed)
        assertEquals(7, parsed.viewerId)
        assertTrue(parsed.isIdrFlag)
        assertTrue(parsed.hasSpsPpsFlag)
        assertEquals(1920, parsed.width)
        assertEquals(1080, parsed.height)
        assertEquals(0x01020304L, parsed.tsMs)
        assertContentEquals(nal, parsed.nalBytes)

        // Mutating the original direct buffer must not affect the copied packet.
        buf.put(DecodedFramePacket.HEADER_SIZE, 0x7F)
        assertEquals(0x00, parsed.nalBytes[0])
    }

    @Test
    fun parseDecodeFrameRejectsShortPayload() {
        val tooShort = ByteBuffer.allocate(DecodedFramePacket.HEADER_SIZE)
        assertNull(AnnexBParser.parseDecodeFrame(tooShort))
    }

    @Test
    fun parseDecodeFrameHandlesUnsignedDimensionsAndTimestamp() {
        val nal = byteArrayOf(0x00, 0x00, 0x01, 0x41, 0x9A.toByte())
        val buf = ByteBuffer.allocate(DecodedFramePacket.HEADER_SIZE + nal.size)
            .order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(1)
        buf.put(0)
        buf.putShort(3840.toShort())
        buf.putShort(2160.toShort())
        buf.putInt(0xFFFFFFFF.toInt())
        buf.put(nal)
        buf.flip()

        val parsed = AnnexBParser.parseDecodeFrame(buf)
        assertNotNull(parsed)
        assertEquals(3840, parsed.width)
        assertEquals(2160, parsed.height)
        assertEquals(0xFFFFFFFFL, parsed.tsMs)
        assertFalse(parsed.isIdrFlag)
        assertFalse(parsed.hasSpsPpsFlag)
    }

    @Test
    fun inspectExtractsNormalizedSpsPpsAndIdrFromMixedStartCodes() {
        val stream = byteArrayOf(
            // 3-byte start code + SPS (type 7: 0x67)
            0x00, 0x00, 0x01, 0x67, 0x42, 0xE0.toByte(), 0x1F,
            // 4-byte start code + PPS (type 8: 0x68)
            0x00, 0x00, 0x00, 0x01, 0x68, 0xCE.toByte(), 0x3C, 0x80.toByte(),
            // 3-byte start code + IDR slice (type 5: 0x65)
            0x00, 0x00, 0x01, 0x65, 0x88.toByte(), 0x84.toByte(),
        )

        val result = AnnexBParser.inspect(stream)
        assertTrue(result.hasIdr)
        assertTrue(result.hasVcl)
        assertContentEquals(
            byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0.toByte(), 0x1F),
            result.sps,
        )
        assertContentEquals(
            byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x68, 0xCE.toByte(), 0x3C, 0x80.toByte()),
            result.pps,
        )
    }

    @Test
    fun inspectRecognizesNonIdrPFrameWithoutParameterSets() {
        val pFrame = byteArrayOf(
            0x00, 0x00, 0x00, 0x01, 0x41, 0x9A.toByte(), 0x22, 0x11,
        )

        val result = AnnexBParser.inspect(pFrame)
        assertNull(result.sps)
        assertNull(result.pps)
        assertFalse(result.hasIdr)
        assertTrue(result.hasVcl)
    }

    @Test
    fun inspectHandlesConfigOnlyPacketWithoutVcl() {
        val configOnly = byteArrayOf(
            0x00, 0x00, 0x00, 0x01, 0x67, 0x64, 0x00, 0x28,
            0x00, 0x00, 0x00, 0x01, 0x68, 0xEE.toByte(), 0x3C, 0xB0.toByte(),
        )

        val result = AnnexBParser.inspect(configOnly)
        assertNotNull(result.sps)
        assertNotNull(result.pps)
        assertFalse(result.hasIdr)
        assertFalse(result.hasVcl)
    }
}

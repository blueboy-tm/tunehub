package dev.tunehub.app

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.IOException

class ExtractionIpcTest {
    private fun frame(kind: Int, text: String): ByteArray {
        val out = ByteArrayOutputStream()
        ExtractionIpc.writeFrame(out, kind, text)
        return out.toByteArray()
    }

    @Test fun largeAndUnicodeFramesRoundTrip() {
        val text = "سلام🎵\u0000" + "x".repeat(2 * 1024 * 1024)
        assertEquals(ExtractionIpc.Reply(ExtractionIpc.STRING, text),
            ExtractionIpc.readFrame(ByteArrayInputStream(frame(ExtractionIpc.STRING, text))))
    }

    @Test fun oversizedReplyReturnsFixedError() {
        val data = frame(ExtractionIpc.STRING, "x".repeat(ExtractionIpc.MAX_PAYLOAD + 1))
        assertEquals(ExtractionIpc.Reply(ExtractionIpc.ERROR, "output_limit"),
            ExtractionIpc.readFrame(ByteArrayInputStream(data)))
    }

    private fun invalid(kind: Int, length: Int, payload: ByteArray = byteArrayOf()) {
        val raw = ByteArrayOutputStream()
        DataOutputStream(raw).use { it.writeByte(kind); it.writeInt(length); it.write(payload) }
        try {
            ExtractionIpc.readFrame(ByteArrayInputStream(raw.toByteArray()))
            fail("Accepted malformed frame")
        } catch (_: IOException) {}
    }

    @Test fun rejectsMalformedOrTruncatedFrames() {
        invalid(99, 0)
        invalid(ExtractionIpc.STRING, -1)
        invalid(ExtractionIpc.STRING, ExtractionIpc.MAX_PAYLOAD + 1)
        invalid(ExtractionIpc.STRING, 4, byteArrayOf(1))
        invalid(ExtractionIpc.STRING, 1, byteArrayOf(0xff.toByte()))
        invalid(ExtractionIpc.ERROR, 65)
        invalid(ExtractionIpc.MAP, 65537)
        invalid(ExtractionIpc.ERROR, 3, "A B".toByteArray())
    }

    @Test fun fixedErrorRoundTrips() {
        assertEquals(ExtractionIpc.Reply(ExtractionIpc.ERROR, "engine_initialization_failed"),
            ExtractionIpc.readFrame(ByteArrayInputStream(frame(ExtractionIpc.ERROR, "engine_initialization_failed"))))
    }
}

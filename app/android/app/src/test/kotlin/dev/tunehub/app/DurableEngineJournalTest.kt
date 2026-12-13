package dev.tunehub.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.IOException

class DurableEngineJournalTest {
    private data class Selection(val sequence: Int, val active: String, val pending: String) {
        fun encode() = "$sequence:$active:$pending".toByteArray()
    }

    private val prior = Selection(1, "current", "")
    private val staged = Selection(2, "current", "new")
    private val staleRollback = Selection(1, "current", "bundled")

    private class Disk(initial: Selection?) {
        var disk = initial?.encode()
        var failBeforePublication = false
        var failAfterPublication = false
        var failSync = false
        var failRead = false
        var nextRead: (() -> ByteArray?)? = null
        var writes = 0
        var syncs = 0

        val journal = DurableEngineJournal(
            Selection(0, "", ""),
            read = {
                if (failRead) throw IOException("read failed")
                val override = nextRead
                nextRead = null
                if (override == null) disk else override()
            },
            publish = {
                writes++
                if (failBeforePublication) throw IOException("finishWrite failed before rename")
                disk = it
                if (failAfterPublication) throw IOException("finishWrite failed after rename")
            },
            sync = {
                syncs++
                if (failSync) throw IOException("directory sync failed")
            },
            decode = {
                val (sequence, active, pending) = it.decodeToString().split(':')
                Selection(sequence.toInt(), active, pending)
            },
        ).also { it.open() }
    }

    @Test
    fun finishWriteFailureAfterPublicationRecoversNewSequenceBeforeRollback() {
        val file = Disk(prior)
        file.failAfterPublication = true
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        assertThrows(IOException::class.java) { file.journal.write(staleRollback.encode()) }
        assertEquals(1, file.writes)

        file.failAfterPublication = false
        val verified = file.journal.verified()
        assertEquals(staged, verified)
        val rollback = verified.copy(pending = "bundled")
        assertEquals(rollback, file.journal.write(rollback.encode()))
        assertEquals(2, rollback.sequence)
        assertEquals(prior.active, rollback.active)
    }

    @Test
    fun finishWriteFailureBeforePublicationRecoversPreviousJournal() {
        val file = Disk(prior)
        file.failBeforePublication = true
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        assertThrows(IOException::class.java) { file.journal.write(staleRollback.encode()) }
        file.failBeforePublication = false
        assertEquals(prior, file.journal.verified())
        assertEquals(staged, file.journal.write(staged.encode()))
    }

    @Test
    fun directorySyncFailureKeepsMutationsBlockedUntilSyncSucceeds() {
        val file = Disk(prior)
        file.failSync = true
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        assertThrows(IOException::class.java) { file.journal.verified() }
        assertThrows(IOException::class.java) { file.journal.write(staleRollback.encode()) }
        assertEquals(1, file.writes)

        file.failSync = false
        val before = file.syncs
        assertEquals(staged, file.journal.verified())
        assertEquals(before + 1, file.syncs)
    }

    @Test
    fun readBackFailureBlocksEvenIfPublicationAndSyncSucceeded() {
        val file = Disk(prior)
        file.failRead = true
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        assertThrows(IOException::class.java) { file.journal.verified() }
        assertThrows(IOException::class.java) { file.journal.write(staleRollback.encode()) }

        file.failRead = false
        assertEquals(staged, file.journal.verified())
    }

    @Test
    fun readBackMismatchRequiresStableReload() {
        val file = Disk(prior)
        file.nextRead = { prior.encode() }
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        file.nextRead = {
            file.nextRead = { prior.encode() }
            staged.encode()
        }
        assertThrows(IOException::class.java) { file.journal.verified() }
        assertThrows(IOException::class.java) { file.journal.write(staleRollback.encode()) }

        assertEquals(staged, file.journal.verified())
    }

    @Test
    fun recoveryCannotLowerSequenceOnceTheNewJournalHasBeenObserved() {
        val file = Disk(prior)
        file.failSync = true
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        assertThrows(IOException::class.java) { file.journal.verified() }

        file.failSync = false
        file.disk = prior.encode()
        assertThrows(IOException::class.java) { file.journal.verified() }
        assertThrows(IOException::class.java) { file.journal.write(staleRollback.encode()) }
        assertEquals(1, file.writes)
    }

    @Test
    fun missingOrUnrelatedJournalFailsClosed() {
        val file = Disk(prior)
        file.failAfterPublication = true
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        for (unexpected in listOf(null, Selection(1, "other", "").encode(), byteArrayOf(0))) {
            file.disk = unexpected
            assertThrows(IOException::class.java) { file.journal.verified() }
            assertThrows(IOException::class.java) { file.journal.write(staleRollback.encode()) }
        }
        assertEquals(1, file.writes)
    }

    @Test
    fun aNeverPublishedFirstJournalCanRecoverVerifiedAbsence() {
        val file = Disk(null)
        file.failBeforePublication = true
        assertThrows(IOException::class.java) { file.journal.write(staged.encode()) }
        assertEquals(Selection(0, "", ""), file.journal.verified())
        file.failBeforePublication = false
        assertEquals(staged, file.journal.write(staged.encode()))
    }
}

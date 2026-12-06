package com.motortrack.motor_track.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderParserTest {
    // SmsTemplate.mtnDefault.regexSource from the Dart side; sms_template_test.dart pins the same string.
    private val mtnRegex =
        "^\\s*\\s*You\\s*have\\s*received\\s*([0-9][0-9,]*(?:\\.[0-9]+)?)\\s*RWF\\s*from\\s*(.+?)\\s*\\(\\s*([*0-9][*0-9 ]*?)\\s*\\)" +
            "\\s*at\\s*(\\d{4}-\\d{2}-\\d{2}\\s+\\d{1,2}:\\d{2}(?::\\d{2})?)\\s*(?:.*?)\\s*Balance:\\s*(?:.*?)\\s*RWF\\.\\s*FT\\s*Id:\\s*" +
            "([A-Za-z0-9](?:[A-Za-z0-9./-]*[A-Za-z0-9])?)\\s*\\.\\s*"
    private val parser = ReaderParser(mtnRegex, listOf("amount", "name", "phone", "datetime", "txid"))

    // SmsTemplate.mtnBefore.regexSource: what Readers set up before 0.6.2 stored.
    private val oldRegex =
        "^\\s*\\s*You\\s*have\\s*received\\s*([0-9][0-9,]*(?:\\.[0-9]+)?)\\s*RWF\\s*from\\s*(.+?)\\s*\\(\\s*([*0-9][*0-9 ]*?)\\s*\\)" +
            "\\s*at\\s*(\\d{4}-\\d{2}-\\d{2}\\s+\\d{1,2}:\\d{2}(?::\\d{2})?)\\s*\\.\\s*Balance:\\s*(?:.*?)\\s*RWF\\.\\s*FT\\s*Id:\\s*([A-Za-z0-9]+)\\s*\\.\\s*"

    // Money sent to MTN MoMo from an Airtel number (made-up names and numbers).
    private val airtel =
        "You have received 6000 RWF from XXX HABIMANA (*****915) at 2026-11-22 21:55:57. Message from sender: " +
            "Sender:XXX HABIMANA,AcctId:730000001,FSPId:073,FSP:Airtel. Balance:8909 RWF. FT Id: 32100000001."

    @Test
    fun readsMoneySentFromAirtel() {
        val p = parser.parse(airtel)!!
        assertEquals(6000, p.amount)
        assertEquals("XXX HABIMANA", p.name)
        assertEquals("*****915", p.phone)
        assertEquals("32100000001", p.txId)
        // 21:55:57 in Kigali is 19:55:57 UTC on 22 Nov 2026.
        assertEquals(1795377357000L, p.paidAtMillis)
    }

    @Test
    fun readsDottedTransactionIdsAndSkipsNumbers() {
        // What SmsTemplate.fromSample makes of an invented wording: {num} for the unmarked phone, a dotted id.
        val regex = "^\\s*\\s*Received\\s*RWF\\s*([0-9][0-9,]*(?:\\.[0-9]+)?)\\s*from\\s*(.+?)\\s*(?:\\d+)\\s*Ref\\s*" +
            "([A-Za-z0-9](?:[A-Za-z0-9./-]*[A-Za-z0-9])?)\\s*\\.\\s*"
        val p = ReaderParser(regex, listOf("amount", "name", "txid"))
            .parse("Received RWF 12,500 from Aline UWASE 0789876543 Ref CI241123.0901.B54321.")!!
        assertEquals(12500, p.amount)
        assertEquals("Aline UWASE", p.name)
        assertEquals("CI241123.0901.B54321", p.txId)
        assertEquals("30012345678", parser.parse(
            "You have received 6000 RWF from Xxx MUGABO (*********123) at 2026-11-02 19:57:24 . Balance:25000 RWF. FT Id: 30012345678.",
        )!!.txId)
    }

    @Test
    fun theOldPatternMissedAirtel() {
        val old = ReaderParser(oldRegex, listOf("amount", "name", "phone", "datetime", "txid"))
        assertNull(old.parse(airtel))
        val mtn = "You have received 6000 RWF from Xxx MUGABO (*********123) at 2026-11-02 19:57:24 . Balance:25000 RWF. FT Id: 30012345678."
        assertEquals("30012345678", old.parse(mtn)!!.txId)
    }

    @Test
    fun readsTheRealSample() {
        val p = parser.parse(
            "You have received 6000 RWF from Xxx MUGABO (*********123) at 2026-11-02 19:57:24 . Balance:25000 RWF. FT Id: 30012345678.",
        )!!
        assertEquals(6000, p.amount)
        assertEquals("Xxx MUGABO", p.name)
        assertEquals("*********123", p.phone)
        assertEquals("30012345678", p.txId)
        // 19:57:24 in Kigali is 17:57:24 UTC.
        assertEquals(1793642244000L, p.paidAtMillis)
    }

    @Test
    fun handlesSeparatorsSpacingAndLineBreaks() {
        val p = parser.parse(
            "You have received  12,000 RWF from Jean Claude  NIYONSABA (*********021)\nat 2026-11-03 07:05:00. Balance:28,917 RWF.FT Id:31670000001.",
        )!!
        assertEquals(12000, p.amount)
        assertEquals("Jean Claude NIYONSABA", p.name)
        assertEquals("31670000001", p.txId)
    }

    @Test
    fun ignoresOtherMessages() {
        assertNull(parser.parse("You have transferred 5000 RWF to Grace (*********777) at 2026-11-03 10:00:00. Fee: 100 RWF."))
        assertNull(parser.parse("Your bundle balance is 1.2 GB"))
    }

    // SmsTemplate.mtnAccount.regexSource; reader_formats_test.dart pins the same string.
    private val accountRegex =
        "^\\s*\\s*You\\s*have\\s*received\\s*([0-9][0-9,]*(?:\\.[0-9]+)?)\\s*RWF\\s*from\\s*(.+?)\\s*on\\s*your\\s*mobile\\s*money\\s*account\\s*at\\s*" +
            "(\\d{4}-\\d{2}-\\d{2}\\s+\\d{1,2}:\\d{2}(?::\\d{2})?)\\s*(?:.*?)\\s*balance:\\s*(?:.*?)\\s*RWF\\.\\s*Financial\\s*Transaction\\s*Id:\\s*" +
            "([A-Za-z0-9](?:[A-Za-z0-9./-]*[A-Za-z0-9])?)\\s*\\.\\s*"

    // The built-ins as a Reader phone stores them since 0.8.0, in order.
    private val builtIns = ReaderParser.ofTemplates(
        listOf(
            StoredTemplate(mtnRegex, listOf("amount", "name", "phone", "datetime", "txid")),
            StoredTemplate(accountRegex, listOf("amount", "name", "datetime", "txid")),
        ),
    )

    // Three anonymised messages from November 2026 (reader_formats_test.dart uses the same).
    private val accountWording =
        "You have received 6000 RWF from XXX NSENGIYUMVA on your mobile money account at 2026-11-27 20:27:03. " +
            "Message from Sender:XXX NSENGIYUMVA,AcctId:XXXXXX318,FSP:Airtel. Your new balance:7029 RWF. " +
            "Financial Transaction Id: 48907312265."
    private val mtnWording =
        "You have received 6000 RWF from Jean HABIMANA (*********247) at 2026-11-27 20:38:48 . Balance:13029 RWF. " +
            "FT Id: 48907645193."
    private val airtelWording =
        "You have received 6000 RWF from Patrick UWIMANA (*********762) at 2026-11-25 21:45:39. Message from sender: " +
            "Sender:Patrick UWIMANA,AcctId:738164502,FSPId:073,FSP:Airtel. Balance:10369 RWF. FT Id: 48861479027."

    @Test
    fun theSingleTemplateMissedTheAccountWording() {
        assertNull(parser.parse(accountWording))
        assertEquals("48907645193", parser.parse(mtnWording)!!.txId)
        assertEquals("48861479027", parser.parse(airtelWording)!!.txId)
    }

    @Test
    fun theBuiltInsReadAllThreeWordings() {
        val a = builtIns.parse(accountWording)!!
        assertEquals(6000, a.amount)
        assertEquals("XXX NSENGIYUMVA", a.name)
        assertNull(a.phone)
        assertEquals("48907312265", a.txId)
        // 20:27:03 in Kigali is 18:27:03 UTC on 27 Nov 2026.
        assertEquals(1795804023000L, a.paidAtMillis)

        val b = builtIns.parse(mtnWording)!!
        assertEquals("Jean HABIMANA", b.name)
        assertEquals("*********247", b.phone)
        assertEquals("48907645193", b.txId)

        val c = builtIns.parse(airtelWording)!!
        assertEquals("Patrick UWIMANA", c.name)
        assertEquals("*********762", c.phone)
        assertEquals("48861479027", c.txId)
    }

    @Test
    fun theBuiltInsStillIgnoreOtherMessages() {
        assertNull(builtIns.parse("You have transferred 5000 RWF to Grace (*********777) at 2026-11-03 10:00:00. Fee: 100 RWF."))
        assertNull(builtIns.parse("Your bundle balance is 1.2 GB"))
        assertTrue(ReaderParser.ofTemplates(emptyList()).isEmpty)
    }

    @Test
    fun unknownNamesGoToReviewOnlyWhenTheyLookLikeADriver() {
        val usernames = setOf("JEAN HABIMANA", "ERIC NSENGIYUMVA")
        val rates = setOf(6000, 42000)
        // The masked first name of the account wording: the surname is a driver's.
        val a = builtIns.parse(accountWording)!!
        assertTrue(ReaderParser.looksLikeDriver(a.name, 1500, usernames, rates))
        // A whole number of days (or of a weekly rate) from a stranger.
        assertTrue(ReaderParser.looksLikeDriver("Grace UWASE", 12000, usernames, rates))
        assertTrue(ReaderParser.looksLikeDriver("Grace UWASE", 84000, usernames, rates))
        // Neither: most likely not rent.
        assertFalse(ReaderParser.looksLikeDriver("Grace UWASE", 2500, usernames, rates))
        assertFalse(ReaderParser.looksLikeDriver("Grace UWASE", 0, usernames, rates))
        assertFalse(ReaderParser.looksLikeDriver("Grace UWASE", 6000, usernames, emptySet()))
        assertEquals("NSENGIYUMVA", ReaderParser.surname("  xxx   Nsengiyumva "))
    }

    @Test
    fun formerDriversWhoOweAlwaysGoToReview() {
        val usernames = setOf("JEAN HABIMANA")
        val former = setOf("XXX DIDIER", "ALICE UMUTONI")
        val rates = setOf(6000)
        // A former driver who owes: Needs review whatever the amount.
        assertEquals(ReviewSms.FORMER_DRIVER, ReaderParser.reviewReason("ALICE UMUTONI", 2500, usernames, former, emptySet(), rates))
        assertEquals(ReviewSms.FORMER_DRIVER, ReaderParser.reviewReason("XXX DIDIER", 6000, usernames, former, emptySet(), rates))
        // Marked "Not a driver": skipped, even a former driver.
        assertNull(ReaderParser.reviewReason("XXX DIDIER", 6000, usernames, former, setOf("XXX DIDIER"), rates))
        // A former driver who owes nothing is no longer in the list: an unknown name like any other.
        assertEquals(ReviewSms.UNKNOWN_NAME, ReaderParser.reviewReason("PAUL MUGISHA", 12000, usernames, emptySet(), emptySet(), rates))
        assertNull(ReaderParser.reviewReason("PAUL MUGISHA", 2500, usernames, emptySet(), emptySet(), rates))
    }

    @Test
    fun spotsIncomingMoneyAndNormalizesNames() {
        assertTrue(ReaderParser.looksLikeIncoming("Y'ello! You have received 6000 RWF from ..."))
        assertFalse(ReaderParser.looksLikeIncoming("Your bundle is active"))
        assertEquals("XXX MUGABO", ReaderParser.normName("  xxx   Mugabo "))
    }
}

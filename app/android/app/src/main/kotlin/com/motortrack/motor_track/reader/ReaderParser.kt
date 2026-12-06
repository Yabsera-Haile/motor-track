package com.motortrack.motor_track.reader

import java.util.Calendar
import java.util.GregorianCalendar
import java.util.TimeZone
import java.util.regex.Pattern

/** One payment read from an M-Money SMS. */
data class ParsedPayment(
    val amount: Int,
    val name: String,
    val phone: String?,
    /** Payment time from the SMS text, or null if the template has no {datetime}. */
    val paidAtMillis: Long?,
    val txId: String,
)

/**
 * Applies the pattern the app compiled from the SMS template (SmsTemplate.regexSource
 * in Dart), so the background reader reads messages exactly like the setup screens.
 * [groups] names the field each capture group holds: amount, name, phone, datetime, txid.
 */
class ReaderParser(regex: String, private val groups: List<String>) {
    private val pattern: Pattern = Pattern.compile(regex, Pattern.CASE_INSENSITIVE or Pattern.DOTALL)

    fun parse(body: String): ParsedPayment? {
        val m = pattern.matcher(body)
        if (!m.find()) return null
        val values = HashMap<String, String>()
        for ((i, field) in groups.withIndex()) {
            values[field] = (m.group(i + 1) ?: return null).trim()
        }
        val amount = values["amount"]?.replace(",", "")?.toDoubleOrNull()?.toInt() ?: return null
        val name = values["name"]?.replace(Regex("\\s+"), " ") ?: return null
        val txId = values["txid"] ?: return null
        if (amount <= 0 || name.isEmpty() || txId.isEmpty()) return null
        return ParsedPayment(
            amount = amount,
            name = name,
            phone = values["phone"]?.replace(" ", ""),
            paidAtMillis = values["datetime"]?.let(::kigaliMillis),
            txId = txId,
        )
    }

    companion object {
        /** Tries each template in order; the first one that fits reads the message. */
        fun ofTemplates(templates: List<StoredTemplate>): TemplateSet = TemplateSet(templates.map { ReaderParser(it.regex, it.groups) })

        private val incoming = Regex("\\breceived\\b", RegexOption.IGNORE_CASE)
        private val dateTime = Regex("(\\d{4})-(\\d{2})-(\\d{2})\\s+(\\d{1,2}):(\\d{2})(?::(\\d{2}))?")

        /** Looks like money received, even if it doesn't fit the template. */
        fun looksLikeIncoming(body: String): Boolean = incoming.containsMatchIn(body)

        /** Same rule as the database: ignore case and repeated spaces. */
        fun normName(name: String): String = name.trim().replace(Regex("\\s+"), " ").uppercase()

        /** The last word of a name, normalized ("XXX NSENGIYUMVA" -> "NSENGIYUMVA"). */
        fun surname(name: String): String = normName(name).substringAfterLast(' ')

        /**
         * A payment from a name on no bike that is still worth a person's look: the
         * amount is a whole number of some bike's rate, or the surname is a registered
         * username's surname (MTN sometimes masks the first name). Anything else is
         * most likely money that isn't rent.
         */
        fun looksLikeDriver(name: String, amount: Int, usernames: Set<String>, rates: Set<Int>): Boolean {
            if (amount > 0 && rates.any { it > 0 && amount % it == 0 }) return true
            val s = surname(name)
            return s.length > 1 && usernames.any { surname(it) == s }
        }

        /**
         * A payment from a name on no bike now ([name] normalized): [ReviewSms.FORMER_DRIVER]
         * for a former driver who still owes, [ReviewSms.UNKNOWN_NAME] when it looks like a
         * driver's, null to skip it. Names marked "Not a driver" are always skipped.
         */
        fun reviewReason(
            name: String,
            amount: Int,
            usernames: Set<String>,
            reviewNames: Set<String>,
            ignored: Set<String>,
            rates: Set<Int>,
        ): String? = when {
            name in ignored -> null
            name in reviewNames -> ReviewSms.FORMER_DRIVER
            looksLikeDriver(name, amount, usernames, rates) -> ReviewSms.UNKNOWN_NAME
            else -> null
        }

        /** "2026-11-02 19:57:24" in Kigali (UTC+2, no daylight saving) to epoch millis. */
        fun kigaliMillis(text: String): Long? {
            val m = dateTime.find(text) ?: return null
            val g = m.groupValues
            val cal = GregorianCalendar(TimeZone.getTimeZone("GMT+02:00"))
            cal.clear()
            cal.set(g[1].toInt(), g[2].toInt() - 1, g[3].toInt(), g[4].toInt(), g[5].toInt(), g[6].ifEmpty { "0" }.toInt())
            cal.set(Calendar.MILLISECOND, 0)
            return cal.timeInMillis
        }
    }
}

/** Every message format a Reader knows (MTN's own wordings plus any made with Fix). */
class TemplateSet(private val parsers: List<ReaderParser>) {
    val isEmpty: Boolean get() = parsers.isEmpty()

    fun parse(body: String): ParsedPayment? {
        for (p in parsers) return p.parse(body) ?: continue
        return null
    }
}

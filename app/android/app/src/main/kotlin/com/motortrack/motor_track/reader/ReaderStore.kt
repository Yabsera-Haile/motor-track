package com.motortrack.motor_track.reader

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/** An SMS waiting to be read and uploaded. [smsId] is the inbox row id, when known. */
data class QueuedSms(val address: String, val body: String, val dateMillis: Long, val smsId: Long? = null)

/** One message format the Reader understands: the pattern the app compiled and its field order. */
data class StoredTemplate(val regex: String, val groups: List<String>)

/**
 * A message from the M-Money sender that needs a person. Either it says money was
 * received but fits none of the templates ([UNREADABLE]; tried again on every run,
 * so a new template picks it up by itself), or it was read but the name is on no
 * bike while the amount or surname looks like a driver's ([UNKNOWN_NAME]), or the name is a
 * former driver's who still owes ([FORMER_DRIVER]). It stays
 * on this phone until someone types it in or dismisses it.
 */
data class ReviewSms(
    val address: String,
    val body: String,
    val dateMillis: Long,
    val smsId: Long?,
    val reason: String = UNREADABLE,
) {
    /** Stable id: the inbox row id, or a hash of the message when it came straight from the receiver. */
    val id: String get() = smsId?.let { "sms:$it" } ?: "h:${(address + "\n" + body).hashCode()}"

    fun toQueued() = QueuedSms(address, body, dateMillis, smsId)

    companion object {
        const val UNREADABLE = "unreadable"
        const val UNKNOWN_NAME = "unknown_name"
        const val FORMER_DRIVER = "former_driver"
    }
}

/**
 * The Reader's settings and progress on this phone, shared by the app, the SMS
 * receiver and the background job. Written by the app through ReaderChannel.
 */
class ReaderStore(context: Context) {
    private val prefs = context.getSharedPreferences("motor_track_reader", Context.MODE_PRIVATE)

    var enabled: Boolean
        get() = prefs.getBoolean("enabled", false)
        set(v) = prefs.edit().putBoolean("enabled", v).apply()

    var url: String? by string("url")
    var publishableKey: String? by string("publishable_key")
    var readerKey: String? by string("reader_key")
    var sender: String? by string("sender")
    var lastError: String? by string("last_error")
    var lastResult: String? by string("last_result")

    /**
     * The message formats to try, in order. Readers set up before 0.8.0 saved a
     * single pattern under "regex" and "groups"; that one is read as a list of one.
     */
    var templates: List<StoredTemplate>
        get() {
            val json = prefs.getString("templates", null)
            if (json == null) {
                val regex = prefs.getString("regex", null) ?: return emptyList()
                val groups = prefs.getString("groups", "")!!.split(',').filter { it.isNotEmpty() }
                return listOf(StoredTemplate(regex, groups))
            }
            val arr = JSONArray(json)
            return (0 until arr.length()).map {
                val o = arr.getJSONObject(it)
                val g = o.getJSONArray("groups")
                StoredTemplate(o.getString("regex"), (0 until g.length()).map(g::getString))
            }
        }
        set(v) {
            val arr = JSONArray()
            for (t in v) arr.put(JSONObject().put("regex", t.regex).put("groups", JSONArray(t.groups)))
            prefs.edit().putString("templates", arr.toString()).remove("regex").remove("groups").apply()
        }

    /** Normalized MoMo usernames of registered vehicles. Everything else is ignored. */
    var usernames: Set<String>
        get() = prefs.getString("usernames", "")!!.split('\n').filter { it.isNotEmpty() }.toSet()
        set(v) = prefs.edit().putString("usernames", v.joinToString("\n")).apply()

    /** Normalized MoMo names of former drivers who still owe: always Needs review, never uploaded by themselves. */
    var reviewNames: Set<String>
        get() = prefs.getString("review_names", "")!!.split('\n').filter { it.isNotEmpty() }.toSet()
        set(v) = prefs.edit().putString("review_names", v.joinToString("\n")).apply()

    /** What registered bikes are charged per day, week or month: a payment of a multiple of one looks like a driver's. */
    var rates: Set<Int>
        get() = prefs.getString("rates", "")!!.split(',').mapNotNull { it.toIntOrNull() }.filter { it > 0 }.toSet()
        set(v) = prefs.edit().putString("rates", v.joinToString(",")).apply()

    /** Normalized names someone marked "Not a driver": never put on Needs review again. */
    var ignoredNames: Set<String>
        get() = prefs.getString("ignored_names", "")!!.split('\n').filter { it.isNotEmpty() }.toSet()
        set(v) = prefs.edit().putString("ignored_names", v.joinToString("\n")).apply()

    /** Readable payments from names on no bike that were left out (not like a driver's, or marked not a driver). */
    var skippedTotal: Int
        get() = prefs.getInt("skipped_total", 0)
        set(v) = prefs.edit().putInt("skipped_total", v).apply()

    /** Inbox messages newer than this have not been looked at yet. */
    var checkpointMillis: Long
        get() = prefs.getLong("checkpoint", 0L)
        set(v) = prefs.edit().putLong("checkpoint", v).apply()

    /** When this phone's Reader was set up: looking back never goes before it. 0 if unknown (before 0.8.0). */
    var setupMillis: Long
        get() = prefs.getLong("setup", 0L)
        set(v) = prefs.edit().putLong("setup", v).apply()

    var lastRunMillis: Long
        get() = prefs.getLong("last_run", 0L)
        set(v) = prefs.edit().putLong("last_run", v).apply()

    /** The size of the Needs review list (unreadable messages and unknown names). */
    val unreadable: Int get() = review().size

    var uploadedTotal: Int
        get() = prefs.getInt("uploaded_total", 0)
        set(v) = prefs.edit().putInt("uploaded_total", v).apply()

    /** Recently handled messages (FT Id, or a body hash), so they are not sent twice. */
    var recent: List<String>
        get() = prefs.getString("recent", "")!!.split('\n').filter { it.isNotEmpty() }
        set(v) = prefs.edit().putString("recent", v.takeLast(500).joinToString("\n")).apply()

    @Synchronized
    fun queue(): List<QueuedSms> {
        val arr = JSONArray(prefs.getString("queue", "[]"))
        return (0 until arr.length()).map {
            val o = arr.getJSONObject(it)
            QueuedSms(o.getString("address"), o.getString("body"), o.getLong("date"), o.optSmsId())
        }
    }

    @Synchronized
    fun setQueue(items: List<QueuedSms>) {
        val arr = JSONArray()
        for (s in items.takeLast(200)) {
            arr.put(JSONObject().put("address", s.address).put("body", s.body).put("date", s.dateMillis).putSmsId(s.smsId))
        }
        prefs.edit().putString("queue", arr.toString()).commit()
    }

    @Synchronized
    fun addToQueue(items: List<QueuedSms>) {
        val all = queue().toMutableList()
        for (s in items) if (all.none { it.body == s.body && it.address == s.address }) all.add(s)
        setQueue(all)
    }

    @Synchronized
    fun review(): List<ReviewSms> {
        val arr = JSONArray(prefs.getString("review", "[]"))
        return (0 until arr.length()).map {
            val o = arr.getJSONObject(it)
            ReviewSms(
                o.getString("address"), o.getString("body"), o.getLong("date"), o.optSmsId(),
                o.optString("reason").ifEmpty { ReviewSms.UNREADABLE },
            )
        }
    }

    @Synchronized
    fun setReview(items: List<ReviewSms>) {
        val arr = JSONArray()
        for (s in items.sortedBy { it.dateMillis }.takeLast(200)) {
            arr.put(
                JSONObject().put("address", s.address).put("body", s.body).put("date", s.dateMillis)
                    .put("reason", s.reason).putSmsId(s.smsId),
            )
        }
        prefs.edit().putString("review", arr.toString()).commit()
    }

    /** Adds messages to Needs review once each; a copy read from the inbox brings its SMS id. */
    @Synchronized
    fun addToReview(items: List<ReviewSms>) {
        val all = review().toMutableList()
        for (s in items) {
            val i = all.indexOfFirst { it.body == s.body && it.address == s.address }
            when {
                i < 0 -> all.add(s)
                all[i].smsId == null && s.smsId != null -> all[i] = s.copy(reason = all[i].reason)
            }
        }
        setReview(all)
    }

    /** Takes one message off Needs review (typed in, or not a payment). False if it wasn't there. */
    @Synchronized
    fun removeFromReview(id: String): Boolean {
        val all = review()
        val left = all.filter { it.id != id }
        if (left.size == all.size) return false
        setReview(left)
        return true
    }

    fun clear() {
        prefs.edit().clear().apply()
    }

    private fun JSONObject.optSmsId(): Long? = if (has("sms_id")) getLong("sms_id") else null

    private fun JSONObject.putSmsId(id: Long?): JSONObject = if (id == null) this else put("sms_id", id)

    private fun string(key: String) = object : kotlin.properties.ReadWriteProperty<Any?, String?> {
        override fun getValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>): String? = prefs.getString(key, null)
        override fun setValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>, value: String?) {
            prefs.edit().putString(key, value).apply()
        }
    }
}

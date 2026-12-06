package com.motortrack.motor_track.reader

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import androidx.core.content.ContextCompat
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * One Reader pass: heartbeat, pull new M-Money SMS from the inbox, read them and
 * upload the ones from registered drivers. Runs when an SMS arrives, every 15
 * minutes, and when the app opens. Messages from anyone else never leave the phone.
 */
class ReaderWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result = lock.withLock {
        withContext(Dispatchers.IO) { runOnce(applicationContext) }
    }

    private fun runOnce(context: Context): Result {
        val store = ReaderStore(context)
        if (!store.enabled) return Result.success()
        val url = store.url
        val key = store.publishableKey
        val readerKey = store.readerKey
        val sender = store.sender
        val parser = ReaderParser.ofTemplates(store.templates)
        if (url == null || key == null || readerKey == null || sender == null || parser.isEmpty) return Result.success()

        val api = ReaderApi(url, key)

        // 0. Needs review: messages a template now reads (e.g. one just added), and
        //    unknown names that are now on a bike, go to the queue.
        val review = store.review()
        val nowReadable = review.filter {
            if (!it.address.equals(sender, ignoreCase = true)) return@filter false
            val p = parser.parse(it.body) ?: return@filter false
            (it.reason != ReviewSms.UNKNOWN_NAME && it.reason != ReviewSms.FORMER_DRIVER) ||
                ReaderParser.normName(p.name) in store.usernames
        }
        if (nowReadable.isNotEmpty()) {
            store.addToQueue(nowReadable.map(ReviewSms::toQueued))
            store.setReview(review - nowReadable.toSet())
        }

        // 1. Heartbeat, and the latest usernames to look for.
        try {
            val sync = api.sync(readerKey, store.unreadable)
            if (!sync.ok) {
                if (sync.error == "bad_key") turnOff(context, store, "This phone's Reader was turned off. Set it up again in Settings.")
                // Its person was made a manager: payments wait here until an owner allows this Reader.
                if (sync.error == "reader_paused") {
                    store.lastError = "Paused: an owner has to allow this phone's Reader (Settings → Manage team). Payments wait on this phone."
                }
                return Result.success()
            }
            store.usernames = sync.usernames.map(ReaderParser::normName).toSet()
            // A server older than 0.8.0 sends no rates; then the app's copy stays.
            if (sync.rates.isNotEmpty()) store.rates = sync.rates.toSet()
            store.reviewNames = sync.reviewNames.map(ReaderParser::normName).toSet()
        } catch (e: IOException) {
            store.lastError = "Couldn't reach the server. Will try again."
            return Result.retry()
        }

        // 2. Pull new messages from the sender into the queue. Money received that
        //    no template reads goes to Needs review instead of being skipped.
        if (hasSmsPermission(context)) {
            val (fresh, newest) = readInbox(context, sender, store.checkpointMillis)
            val (readable, other) = fresh.partition { parser.parse(it.body) != null }
            store.addToQueue(readable)
            store.addToReview(other.filter { ReaderParser.looksLikeIncoming(it.body) }.map { toReview(it) })
            if (newest > store.checkpointMillis) store.checkpointMillis = newest
        } else {
            store.lastError = "SMS permission is off. Turn it on in Settings."
        }

        // 3. Upload the queue, oldest first. Stop on a network problem and retry later.
        val queue = store.queue().sortedBy { it.dateMillis }
        val recent = store.recent.toMutableList()
        var uploaded = 0
        var handled = 0
        var skipped = 0
        val rates = store.rates
        val ignored = store.ignoredNames
        for ((i, sms) in queue.withIndex()) {
            // Only the M-Money sender is ever read (the queue may predate a change of sender).
            if (!sms.address.equals(sender, ignoreCase = true)) continue
            val p = parser.parse(sms.body)
            if (p == null) {
                // Queued straight from the receiver, then found unreadable.
                if (ReaderParser.looksLikeIncoming(sms.body)) store.addToReview(listOf(toReview(sms)))
                handled++
                continue
            }
            val id = p.txId
            if (id in recent) {
                handled++
                continue
            }
            val name = ReaderParser.normName(p.name)
            if (name !in store.usernames) {
                // On no bike: a person looks at it if it seems like a driver's payment, else it's skipped.
                handled++
                // A former driver who still owes: a person picks him (what he pays goes to his old bike).
                val reason = ReaderParser.reviewReason(name, p.amount, store.usernames, store.reviewNames, ignored, rates)
                if (reason != null) {
                    store.addToReview(listOf(toReview(sms, reason)))
                } else {
                    skipped++
                    recent.add(id)
                }
                continue
            }
            try {
                when (api.ingest(readerKey, p, p.paidAtMillis ?: sms.dateMillis)) {
                    "inserted" -> uploaded++
                    "bad_key" -> {
                        turnOff(context, store, "This phone's Reader was turned off. Set it up again in Settings.")
                        return Result.success()
                    }
                    // The server says a person must pick the driver: kept, not marked handled.
                    "needs_review" -> {
                        store.addToReview(listOf(toReview(sms, ReviewSms.FORMER_DRIVER)))
                        handled++
                        continue
                    }
                }
                recent.add(id)
                handled++
            } catch (e: IOException) {
                store.setQueue(queue.drop(i))
                store.recent = recent
                store.lastError = "Couldn't reach the server. ${queue.size - i} payment(s) waiting."
                return Result.retry()
            }
        }
        store.setQueue(emptyList())
        store.recent = recent
        store.uploadedTotal = store.uploadedTotal + uploaded
        if (skipped > 0) store.skippedTotal = store.skippedTotal + skipped
        store.lastRunMillis = System.currentTimeMillis()
        store.lastError = null
        val waiting = store.unreadable
        store.lastResult = when {
            uploaded > 0 -> "Sent $uploaded new payment${if (uploaded == 1) "" else "s"}"
            handled > 0 -> "Checked $handled message${if (handled == 1) "" else "s"}, no new payments"
            else -> "No new messages"
        } + if (waiting > 0) " · $waiting to review" else ""
        return Result.success()
    }

    private fun turnOff(context: Context, store: ReaderStore, why: String) {
        store.enabled = false
        store.readerKey = null
        store.lastError = why
        cancel(context)
    }

    companion object {
        private val lock = Mutex()
        private const val NOW = "motor-track-reader-now"
        private const val PERIODIC = "motor-track-reader-periodic"

        private val online = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

        fun runNow(context: Context) {
            val request = OneTimeWorkRequestBuilder<ReaderWorker>()
                .setConstraints(online)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(NOW, ExistingWorkPolicy.APPEND_OR_REPLACE, request)
        }

        fun schedulePeriodic(context: Context) {
            val request = PeriodicWorkRequestBuilder<ReaderWorker>(15, TimeUnit.MINUTES).setConstraints(online).build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.KEEP, request)
        }

        fun cancel(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(NOW)
            WorkManager.getInstance(context).cancelUniqueWork(PERIODIC)
        }

        fun hasSmsPermission(context: Context): Boolean =
            listOf(Manifest.permission.READ_SMS, Manifest.permission.RECEIVE_SMS).all {
                ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
            }

        /** Messages from [sender] received after [since], oldest first, and the newest date seen. */
        fun readInbox(context: Context, sender: String, since: Long): Pair<List<QueuedSms>, Long> {
            val out = ArrayList<QueuedSms>()
            var newest = since
            context.contentResolver.query(
                Uri.parse("content://sms/inbox"),
                arrayOf("_id", "address", "body", "date"),
                "date > ?",
                arrayOf(since.toString()),
                "date ASC",
            )?.use { c ->
                val id = c.getColumnIndexOrThrow("_id")
                val a = c.getColumnIndexOrThrow("address")
                val b = c.getColumnIndexOrThrow("body")
                val d = c.getColumnIndexOrThrow("date")
                while (c.moveToNext()) {
                    val date = c.getLong(d)
                    if (date > newest) newest = date
                    val address = c.getString(a) ?: continue
                    // Only the chosen M-Money sender; every other SMS is never read.
                    if (address.equals(sender, ignoreCase = true)) {
                        out.add(QueuedSms(address, c.getString(b) ?: "", date, c.getLong(id)))
                    }
                }
            }
            return out to newest
        }

        private fun toReview(sms: QueuedSms, reason: String = ReviewSms.UNREADABLE) =
            ReviewSms(sms.address, sms.body, sms.dateMillis, sms.smsId, reason)

        /**
         * After new templates arrive: messages of the last 30 days (never before setup)
         * that the old templates couldn't read get another chance. Those the new ones
         * read are queued (the server skips any it already has); the rest go to Needs
         * review. Messages the old templates read were handled already and stay so.
         */
        fun rescan(context: Context, store: ReaderStore, old: List<StoredTemplate>) {
            val sender = store.sender ?: return
            if (!hasSmsPermission(context)) return
            val before = ReaderParser.ofTemplates(old)
            val now = ReaderParser.ofTemplates(store.templates)
            val since = maxOf(System.currentTimeMillis() - TimeUnit.DAYS.toMillis(30), store.setupMillis)
            val missed = readInbox(context, sender, since).first
                .filter { before.parse(it.body) == null && ReaderParser.looksLikeIncoming(it.body) }
            val (readable, other) = missed.partition { now.parse(it.body) != null }
            store.addToQueue(readable)
            store.addToReview(other.map { toReview(it) })
        }
    }
}

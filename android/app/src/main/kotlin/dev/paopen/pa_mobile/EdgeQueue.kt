package dev.paopen.pa_mobile

import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Persist the claim before a side effect. After process death its outcome may be unknowable. */
internal class EdgeQueue(file: File) : AutoCloseable {
    private val db = SQLiteDatabase.openOrCreateDatabase(file,null)
    // An in-progress claim only becomes outcome_unknown after process death.
    private val active = mutableSetOf<String>()
    private var nextCleanup = 0L
    init {
        db.execSQL("CREATE TABLE IF NOT EXISTS outbox(id TEXT, kind TEXT, expires INTEGER, body TEXT, PRIMARY KEY(id,kind))")
    }

    @Synchronized
    fun claim(id: String, expires: Long, receivedAt: Long): Boolean {
        val pending = failure(id,"outcome_unknown").put("receivedAt", receivedAt)
        val row = ContentValues().apply {
            put("id",id); put("kind","results")
            put("expires",maxOf(expires,System.currentTimeMillis()+86_400_000L)); put("body",pending.toString())
        }
        if (db.insertWithOnConflict("outbox",null,row,SQLiteDatabase.CONFLICT_IGNORE) == -1L) return false
        active.add(id)
        return true
    }

    @Synchronized
    fun release(id: String) {
        active.remove(id)
    }

    fun failure(id: String, error: String) = edgeJson("id" to id,"ok" to false,"error" to error)

    @Synchronized
    fun finish(id: String, response: JSONObject) {
        val serialized = response.toString()
        val body = if (serialized.toByteArray().size <= 192*1024) serialized else failure(id,"result_too_large").apply {
            for (key in listOf("receivedAt","startedAt","finishedAt")) put(key,response.opt(key))
        }.toString()
        db.execSQL("UPDATE outbox SET body=? WHERE id=? AND kind='results' AND body IS NOT NULL",arrayOf(body,id))
    }

    @Synchronized
    fun report(value: Any?, reason: String? = null) {
        val id = UUID.randomUUID().toString()
        val at = System.currentTimeMillis()
        val kind = if (reason == null) "report" else "wake"
        val body = edgeJson("id" to id,"at" to at,"kind" to kind,"data" to value)
        if (reason != null) body.put("reason",reason.take(512))
        val text = body.toString()
        require(text.toByteArray().size <= 64*1024) { "report_too_large" }
        val expires = at + if (reason == null) 86_400_000L else 600_000L
        db.execSQL("INSERT INTO outbox VALUES(?,?,?,?)",arrayOf<Any>(id,"reports",expires,text))
        db.execSQL("DELETE FROM outbox WHERE rowid IN (SELECT rowid FROM outbox WHERE kind='reports' ORDER BY rowid DESC LIMIT -1 OFFSET 512)")
    }

    @Synchronized
    fun batch(kind: String): JSONArray {
        val now = System.currentTimeMillis()
        if (now >= nextCleanup) {
            db.delete("outbox","expires <= ?",arrayOf(now.toString()))
            nextCleanup = now + 3_600_000L
        }
        val items = JSONArray()
        db.rawQuery("SELECT body,id FROM outbox WHERE kind=? AND expires>? AND body IS NOT NULL ORDER BY rowid LIMIT 16",arrayOf(kind,now.toString())).use {
            var bytes = 0
            while (it.moveToNext()) {
                if (kind == "results" && it.getString(1) in active) continue
                val text = it.getString(0)
                bytes += text.toByteArray().size
                if (bytes > 192*1024) break
                items.put(JSONObject(text))
            }
        }
        return items
    }

    @Synchronized
    fun ack(ids: JSONArray?, reports: Boolean) {
        if (ids == null) return
        for (i in 0 until ids.length()) {
            val id = ids.getString(i)
            if (reports) db.delete("outbox","id=? AND kind='reports'",arrayOf(id))
            else db.execSQL("UPDATE outbox SET body=NULL WHERE id=? AND kind='results'",arrayOf(id))
        }
    }

    @Synchronized
    fun revoke() {
        db.delete("outbox","kind='reports'",null)
        // Keep the claim and a sendable receipt, discarding potentially sensitive payloads.
        val unsent = db.rawQuery("SELECT id,body FROM outbox WHERE kind='results' AND body IS NOT NULL", null).use {
            buildList {
                while (it.moveToNext()) {
                    if (JSONObject(it.getString(1)).optBoolean("ok")) add(it.getString(0))
                }
            }
        }
        for (id in unsent) finish(id,edgeJson("id" to id, "ok" to true, "redacted" to true))
    }

    @Synchronized
    fun pending() = db.rawQuery("SELECT count(*) FROM outbox WHERE expires>? AND body IS NOT NULL",arrayOf(System.currentTimeMillis().toString())).use {
        it.moveToFirst()
        it.getInt(0)
    }

    @Synchronized
    override fun close() = db.close()
}

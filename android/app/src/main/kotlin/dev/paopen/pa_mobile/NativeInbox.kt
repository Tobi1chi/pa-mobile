package dev.paopen.pa_mobile

import android.database.sqlite.SQLiteDatabase
import org.json.JSONObject
import java.io.Closeable
import java.time.Instant

/** Reuse the v1 thread database in place. All mutations run on the runtime's serial executor. */
internal class NativeInbox(path: String, private val scope: String) : Closeable {
    private val db = SQLiteDatabase.openDatabase(path, null, SQLiteDatabase.OPEN_READWRITE)

    init {
        if (meta("edge.scope") != scope) {
            close()
            error("pairing_changed")
        }
    }

    override fun close() = db.close()

    private fun <T> write(action: () -> T): T {
        db.beginTransaction()
        try {
            check(meta("edge.scope") == scope) { "pairing_changed" }
            val value = action()
            db.setTransactionSuccessful()
            return value
        } finally {
            db.endTransaction()
        }
    }

    private fun scalar(sql: String, vararg args: String): String? =
        db.rawQuery(sql, arrayOf(*args)).use { if (it.moveToFirst()) it.getString(0) else null }

    fun meta(key: String) = scalar("SELECT v FROM meta WHERE k=?", key)
    val lastSeq get() = meta("lastSeq")?.toLong() ?: 0L

    private fun saveCursor(seq: Long) {
        db.execSQL("INSERT OR REPLACE INTO meta(k,v) VALUES('lastSeq',?)", arrayOf(seq.toString()))
    }

    fun revoke() = write {
        db.execSQL("INSERT OR REPLACE INTO meta(k,v) VALUES('native.revoked',?)", arrayOf(scope))
    }

    fun resetIfBehind(seq: Long) = write {
        if (seq < lastSeq) saveCursor(seq)
    }

    private fun nextOrd() = scalar("SELECT COALESCE(MAX(ord),0)+1 FROM items")!!.toLong()

    /** Return only after the frame and cursor commit. The caller can now ACK lastSeq. */
    fun apply(frame: JSONObject): Boolean = write {
        val seq = frame.getLong("seq")
        if (seq <= lastSeq) return@write false
        val key = frame.getString("key")
        val type = frame.getString("t")
        val fresh = scalar("SELECT 1 FROM items WHERE id=?", key) == null
        when (type) {
            "approval-state" -> {
                val now = Instant.now().toString()
                val state = frame.getString("state")
                require(state in setOf("approved", "rejected", "handled-elsewhere", "expired"))
                if (fresh) {
                    db.execSQL("""INSERT INTO items(id,ord,type,seq,at,json,state,resolved_at)
                        VALUES(?,?,'approval',?,?,'{}',?,?)""", arrayOf(key,nextOrd(),seq,now,state,now))
                } else {
                    db.execSQL("""UPDATE items SET seq=?, state=?,
                        ord=CASE WHEN state IS NULL THEN ? ELSE ord END,
                        resolved_at=COALESCE(resolved_at,?) WHERE id=?""", arrayOf(seq,state,nextOrd(),now,key))
                }
                dropActions(key)
            }
            "approval", "deliver" -> {
                val at = frame.optString("at", "")
                if (fresh) {
                    db.execSQL("INSERT INTO items(id,ord,type,seq,at,json) VALUES(?,?,?,?,?,?)",
                        arrayOf(key,nextOrd(),type,seq,at,frame.toString()))
                } else {
                    // Never undo a locally chosen button or an earlier approval resolution.
                    db.execSQL("UPDATE items SET seq=?,at=?,json=? WHERE id=?",
                        arrayOf(seq,at,frame.toString(),key))
                }
            }
            else -> error("bad_frame")
        }
        saveCursor(seq)
        fresh
    }

    fun accepted(clientId: String) = write {
        db.delete("outbox", "client_id=?", arrayOf(clientId))
        db.execSQL("UPDATE items SET accepted=1 WHERE id=?", arrayOf("out:$clientId"))
    }

    fun dismiss(key: String) = write {
        db.execSQL("""UPDATE items SET dismissed=1,resolved_at=?,ord=?
            WHERE id=? AND type='approval' AND state IS NULL AND dismissed=0""",
            arrayOf<Any>(Instant.now().toString(),nextOrd(),key))
    }

    private fun active(key: String, choice: String, newChoice: Boolean): Boolean =
        db.rawQuery("SELECT type,json,state,chosen,dismissed FROM items WHERE id=?", arrayOf(key)).use {
            if (!it.moveToFirst()) return false
            if (!it.isNull(2) || it.getInt(4) != 0) return false
            if (newChoice && it.getString(0) == "approval" && !it.isNull(3)) return false
            val item = JSONObject(it.getString(1))
            val buttons = item.optJSONArray("buttons") ?: return false
            if ((0 until buttons.length()).none { i -> buttons.getJSONObject(i).getString("id") == choice }) return false
            val expiry = item.optString("expiresAt", item.optString("callExpiresAt", ""))
            expiry.isEmpty() || Instant.now().isBefore(Instant.parse(expiry))
        }

    fun enqueue(frame: JSONObject, local: Map<String,String>) = write {
        val clientId = frame.getString("clientId")
        val raw = frame.toString()
        if (scalar("SELECT 1 FROM outbox WHERE client_id=?",clientId) != null || scalar("SELECT 1 FROM items WHERE id=?","out:$clientId") != null) return@write
        val now = Instant.now()
        when (frame.getString("t")) {
            "message" -> {
                if (local.isNotEmpty()) frame.put("_local", JSONObject(local))
                db.execSQL("INSERT INTO items(id,ord,type,at,json) VALUES(?,?,'outgoing',?,?)",
                    arrayOf<Any>("out:$clientId",nextOrd(),now.toString(),frame.toString()))
                frame.remove("_local")
            }
            "action" -> {
                val key = frame.getString("key")
                check(active(key, frame.getString("buttonId"), true)) { "approval_unavailable" }
                db.execSQL("UPDATE items SET chosen=? WHERE id=?", arrayOf(frame.getString("buttonId"),key))
            }
            else -> error("bad_frame")
        }
        db.execSQL("INSERT INTO outbox(client_id,created,json) VALUES(?,?,?)",
            arrayOf(clientId,now.toEpochMilli(),raw))
    }

    private fun queued() = db.rawQuery("SELECT json FROM outbox ORDER BY created,rowid",null).use {
        buildList { while (it.moveToNext()) add(it.getString(0)) }
    }

    private fun dropActions(key: String) {
        for (raw in queued()) {
            val f = JSONObject(raw)
            if (f.optString("t") == "action" && f.optString("key") == key)
                db.delete("outbox","client_id=?",arrayOf(f.getString("clientId")))
        }
    }

    fun pending(): List<String> = write {
        queued().filter { raw ->
            val f = JSONObject(raw)
            val keep = f.getString("t") != "action" || active(f.getString("key"), f.getString("buttonId"), false)
            if (!keep) db.delete("outbox","client_id=?",arrayOf(f.getString("clientId")))
            keep
        }
    }
}

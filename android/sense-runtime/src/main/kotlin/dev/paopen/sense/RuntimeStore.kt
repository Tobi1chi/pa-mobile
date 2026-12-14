package dev.paopen.sense

import android.database.sqlite.SQLiteDatabase
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.File

internal fun encode(value: Any?): String = JSONArray().put(value).toString().let { it.substring(1, it.lastIndex) }
internal fun decode(value: String): Any? = JSONTokener(value).nextValue().takeUnless { it == JSONObject.NULL }
internal fun JSONArray.strings(): Set<String> = (0 until length()).map { getString(it) }.toSet()
internal fun validId(id: String): String {
    require(id.matches(Regex("[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,79}"))) { "Invalid runtime id" }
    return id
}

internal class RuntimeStore(val root: File) {
    private val db = SQLiteDatabase.openOrCreateDatabase(File(root.apply { mkdirs() }, "runtime.db"), null)
    init {
        db.execSQL("CREATE TABLE IF NOT EXISTS items (scope TEXT, name TEXT, value TEXT, PRIMARY KEY(scope,name))")
        db.execSQL("CREATE TABLE IF NOT EXISTS records (seq INTEGER PRIMARY KEY, scope TEXT, value TEXT)")
        db.execSQL("CREATE INDEX IF NOT EXISTS records_scope ON records(scope,seq)")
        db.maximumSize = 32L * 1024 * 1024
    }

    fun get(scope: String, key: String): String? =
        db.rawQuery("SELECT value FROM items WHERE scope=? AND name=?", arrayOf(scope,key))
            .use { if (it.moveToFirst()) it.getString(0) else null }

    fun read(scope: String, key: String) = get(scope, key)?.let { JSONObject(it) }

    fun put(scope: String, key: String, value: Any?) {
        if (value == null) db.delete("items", "scope=? AND name=?", arrayOf(scope,key))
        else db.execSQL("INSERT OR REPLACE INTO items VALUES(?,?,?)", arrayOf(scope,key,value.toString()))
    }

    fun keys(scope: String): List<String> = db.rawQuery("SELECT name FROM items WHERE scope=?", arrayOf(scope))
        .use { buildList { while (it.moveToNext()) add(it.getString(0)) } }

    fun record(scope: String, entry: JSONObject, count: Int = 100) {
        db.execSQL("INSERT INTO records(scope,value) VALUES(?,?)", arrayOf(scope, entry.toString()))
        db.execSQL("DELETE FROM records WHERE scope=? AND seq <= (SELECT seq FROM records WHERE scope=? ORDER BY seq DESC LIMIT 1 OFFSET ?)", arrayOf<Any>(scope,scope,count))
    }

    fun records(scope: String, limit: Int) = db.rawQuery(
        "SELECT value FROM records WHERE scope=? ORDER BY seq DESC LIMIT ?",
        arrayOf(scope,limit.coerceIn(1,100).toString())
    ).use { JSONArray().apply { while (it.moveToNext()) put(JSONObject(it.getString(0))) } }

    fun log(key: String, message: String, level: String = "info") {
        record(key, JSONObject().put("at", System.currentTimeMillis()).put("level", level)
            .put("message", message.take(1024)))
    }

    fun transaction(block: () -> Unit) {
        db.beginTransaction()
        try {
            block()
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun close() = db.close()
}

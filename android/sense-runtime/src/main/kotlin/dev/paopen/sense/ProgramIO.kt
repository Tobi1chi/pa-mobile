package dev.paopen.sense

import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.os.CancellationSignal
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/** Script files and user SQL never share a directory with the runtime's own databases. */
internal class ProgramIO(
    private val store: RuntimeStore,
    private val id: String,
    private val run: Execution,
    watch: Boolean = false,
) {
    private val maxBytes = 256 * 1024
    private val base = File(store.root, if (watch) "watches/$id" else "programs/$id")
    private val kv = if (watch) "watch-kv/$id" else "kv/$id"

    fun access(method: String, args: JSONArray): Any? {
        val key = args.optString(0)
        require(key.length <= 4096)
        return when (method) {
            "storage.get" -> store.get(kv,key)?.let(::decode)
            "storage.set" -> {
                store.put(kv,key,encode(args.get(1)))
                true
            }
            "storage.delete" -> { store.put(kv,key,null); true }
            "storage.keys" -> JSONArray(store.keys(kv))
            "http.request" -> request(key, args.optJSONObject(1) ?: JSONObject())
            "sqlite.exec", "sqlite.query" -> sql(method, key, args.getString(1), args.optJSONArray(2) ?: JSONArray())
            else -> files(method, key, args)
        }
    }

    private fun files(method: String, path: String, args: JSONArray): Any {
        val dir = File(base, "files").canonicalFile.apply { mkdirs() }
        val target = File(dir, path).canonicalFile
        require((target == dir && method == "files.list") || target.path.startsWith(dir.path + "/")) {
            "File outside program storage"
        }
        return when (method) {
            "files.read" -> {
                require(target.isFile && target.length() <= maxBytes)
                target.readText()
            }
            "files.write" -> synchronized(store) {
                val bytes = args.getString(1).toByteArray()
                require(bytes.size <= maxBytes)
                val existing = dir.walkTopDown().take(1025).toList()
                require(existing.size <= 1024 && existing.sumOf { it.length() } + bytes.size <= 8L * 1024 * 1024)
                target.parentFile!!.mkdirs()
                target.writeBytes(bytes)
                true
            }
            "files.list" -> JSONArray(target.list()?.toList() ?: error("Not a directory"))
            "files.mkdir" -> synchronized(store) {
                require(dir.walkTopDown().take(1025).count() <= 1024)
                target.mkdirs() || target.isDirectory
            }
            "files.delete" -> target.delete()
            else -> error("Unsupported operation $method")
        }
    }

    private fun request(url: String, options: JSONObject): JSONObject {
        val address = URL(url)
        require(address.protocol in setOf("https", "http") && address.userInfo == null)
        val connection = address.openConnection() as HttpURLConnection
        connection.instanceFollowRedirects = false
        connection.useCaches = false
        connection.requestMethod = options.optString("method","GET").uppercase()
        connection.connectTimeout = 5000
        connection.readTimeout = 5000
        val headers = options.optJSONObject("headers")
        headers?.keys()?.forEach { connection.setRequestProperty(it, headers.getString(it)) }
        run.cancelOperation = { connection.disconnect() }
        try {
            run.check()
            if (options.has("body")) {
                connection.doOutput = true
                connection.outputStream.use { it.write(options.getString("body").toByteArray()) }
            }
            val status = connection.responseCode
            val body = (if (status >= 400) connection.errorStream else connection.inputStream)?.use { stream ->
                val buffer = ByteArray(maxBytes + 1)
                var n = 0
                while (true) {
                    run.check()
                    val read = stream.read(buffer, n, buffer.size - n)
                    if (read < 0) break
                    n += read
                    require(n <= maxBytes) { "HTTP response too large" }
                }
                String(buffer,0,n,Charsets.UTF_8)
            }
            return JSONObject().put("status",status).put("body",body.orEmpty())
        } finally {
            run.cancelOperation = null
            connection.disconnect()
        }
    }

    // Only one statement is prepared. Never pass through ATTACH, VACUUM INTO or PRAGMA.
    private fun sql(method: String, name: String, sql: String, args: JSONArray): Any {
        val query = method == "sqlite.query"
        val verb = sql.trimStart().takeWhile { it.isLetter() }.uppercase()
        require(if (query) verb == "SELECT" else verb in setOf("INSERT","UPDATE","DELETE","CREATE","ALTER","DROP","REPLACE"))
        require(!sql.trim().removeSuffix(";").contains(';')) { "Use one statement per call" }
        val dir = File(base, "db").apply { mkdirs() }
        val file = File(dir, validId(name) + ".sqlite")
        require(file.exists() || (dir.list()?.size ?: 0) < 8)
        val signal = CancellationSignal()
        run.cancelOperation = { signal.cancel() }
        try {
            run.check()
            return SQLiteDatabase.openOrCreateDatabase(file,null).use { db ->
                db.maximumSize = 8L * 1024 * 1024
                if (query) {
                    db.rawQuery(sql, Array(args.length()) { args.getString(it) }, signal).use { cursor ->
                        val rows = JSONArray()
                        var size = 0
                        while (cursor.moveToNext()) {
                            run.check()
                            val row = JSONObject()
                            for (i in 0 until cursor.columnCount) {
                                row.put(cursor.getColumnName(i), when (cursor.getType(i)) {
                                    Cursor.FIELD_TYPE_INTEGER -> cursor.getLong(i)
                                    Cursor.FIELD_TYPE_FLOAT -> cursor.getDouble(i)
                                    Cursor.FIELD_TYPE_NULL -> JSONObject.NULL
                                    Cursor.FIELD_TYPE_STRING -> cursor.getString(i)
                                    else -> error("Use hex() for blobs")
                                })
                            }
                            size += row.toString().length
                            require(rows.length() < 500 && size <= maxBytes) { "Use LIMIT to bound query size" }
                            rows.put(row)
                        }
                        rows
                    }
                } else {
                    db.execSQL(sql, Array<Any?>(args.length()) { args.get(it).takeUnless { value -> value == JSONObject.NULL } })
                    true
                }
            }
        } finally {
            run.cancelOperation = null
        }
    }
}

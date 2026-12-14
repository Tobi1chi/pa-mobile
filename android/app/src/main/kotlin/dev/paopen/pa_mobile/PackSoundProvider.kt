package dev.paopen.pa_mobile

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException

/**
 * The URI stored by NotificationChannel is immutable. Keep it stable across
 * pack switches so a user's channel-level mute survives those switches.
 * The URI identifies a notification group, never an arbitrary file path.
 */
class PackSoundProvider : ContentProvider() {
    companion object {
        private const val PREFS = "pa_notification_sounds"
        private val groups = setOf("3", "4", "gentle")

        private fun wav(app: Context, path: String?): File? {
            if (path == null) return null
            val root = File(app.filesDir, "pa_packs").canonicalFile
            val file = File(path).canonicalFile
            return file.takeIf {
                it.startsWith(root) && it.extension.equals("wav", ignoreCase = true) && it.isFile
            }
        }

        fun resolve(app: Context, group: String, path: String?): Uri? {
            if (group !in groups) return null
            val file = wav(app, path) ?: return null
            val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (prefs.getString(group, null) != file.path) {
                prefs.edit().putString(group, file.path).apply()
            }
            return Uri.parse("content://${app.packageName}.pack-sounds/$group")
        }
    }

    override fun onCreate() = true
    override fun getType(uri: Uri) = "audio/wav"
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val app = requireNotNull(context)
        val group = uri.pathSegments.singleOrNull()
        if (mode != "r" || group == null || group !in groups) throw FileNotFoundException()
        val path = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(group, null)
        return ParcelFileDescriptor.open(wav(app, path) ?: throw FileNotFoundException(), ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?) = null
    override fun insert(uri: Uri, values: ContentValues?) = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?,
                        selectionArgs: Array<out String>?) = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = throw UnsupportedOperationException()
}

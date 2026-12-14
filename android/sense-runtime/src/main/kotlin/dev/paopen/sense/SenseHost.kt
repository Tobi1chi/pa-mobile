package dev.paopen.sense

import org.json.JSONArray

/** Called on background threads. Check Android permissions again inside each adapter. */
interface SenseHost {
    fun allowed(permission: String): Boolean
    fun call(method: String, args: JSONArray): Any?
}

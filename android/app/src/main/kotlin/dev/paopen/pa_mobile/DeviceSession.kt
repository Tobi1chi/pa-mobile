package dev.paopen.pa_mobile

import android.util.Base64
import android.util.Log
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** A paired device owns one logical upstream. All state runs on NativeRuntime.serial. */
internal class DeviceSession(
    private val pair: JSONObject, private var relay:Boolean,
    private val serial:ScheduledThreadPoolExecutor,
    private val opened:()->Unit, private val received:(JSONObject)->Unit,
    private val failed:(String,Int?)->Unit, private val changed:()->Unit,
    private val suspended:()->Unit,
    private val enabled:Boolean
) {
    private var socket:NativeTunnel? = null
    private var peer:HubPeer? = null
    private var onIroh = false
    private var closed = false
    private var resume = false
    private var attempt = 0
    private var token = ""
    private var epoch = 0L
    private var reason="初始连接"
    private var media=mapOf<String,String>()
    private var tx = 0L
    private var rx = 0L
    private var pending = 0
    private val unacked = linkedMapOf<Long,ByteArray>()
    private val transientRequests=mutableSetOf<Long>()
    private val partial = ByteArrayOutputStream()
    private val bytes = mutableMapOf<String,Long>()
    val path get() = if (resume) "offline" else if (onIroh) peer?.path ?: "offline" else if (relay) "relay" else "lan"
    val v2 get() = token.isNotEmpty()
    fun stats() = mapOf("media" to media,"reason" to reason,"rx" to rx,"tx" to tx,"path" to path,"epoch" to epoch,"pendingBytes" to pending,"bytes" to bytes.toMap(),"hub" to v2)
    fun start() = dial(relay)

    private fun dial(useRelay:Boolean) {
        lateinit var ws:NativeTunnel
        ws = NativeTunnel(pair,useRelay,serial,{
            if (resume) ws.send(attach()) else opened()
        },{ packet(it,false) },{ cause,code ->
            if (socket===ws && !closed) {
                if (resume && !relay && pair.getJSONObject("remote").has("relay") && code !in listOf(4401,4409)) {
                    ws.cancel()
                    relay=true
                    dial(true)
                } else if(v2 && !resume && cause in setOf("socket_error","socket_close","socket_timeout") && code !in listOf(4401,4409)) {
                    ws.cancel()
                    socket=null
                    peer?.close()
                    peer=null
                    resume=true
                    suspended()
                    if(pair.getJSONObject("remote").has("relay"))relay=true
                    dial(relay)
                }else failed(cause,code)
            }
        })
        socket=ws
        ws.start()
        if (resume) serial.schedule({
            if (!closed && socket===ws && resume) failed("hub_timeout",null)
        },10,TimeUnit.SECONDS)
    }

    fun negotiate() {
        if (enabled && !v2) send(edgeJson("t" to "hub.open"))
    }
    private fun attach() = edgeJson("t" to "hub.attach","id" to token,"epoch" to epoch,"ack" to rx).toString().toByteArray()

    private var watching: String? = null
    fun capture(frame: ByteArray) { if (onIroh) peer?.capture(frame) }

    private fun upgrade() {
        if (closed || onIroh || resume || peer!=null) return
        val id="hub-"+UUID.randomUUID()
        val p=HubPeer(id,pair,serial,{ if (!closed) send(it) },{ peer?.send(attach()) },
            {packet(it,true)}, {
                if (onIroh && peer?.id==id) {
                    reason=if(path=="iroh-direct")"Iroh 直连就绪" else "Iroh 转为中继"
                    changed()
                }
            }, {lost(id)})
        peer=p
        p.start()
        serial.schedule({if (!onIroh && peer===p) lost(id)},25,TimeUnit.SECONDS)
    }

    private fun lost(id:String) {
        val p=peer ?: return
        if (closed || p.id!=id) return
        peer=null
        p.close()
        if (onIroh) {
            onIroh=false
            PaCallRuntime.transport(false)
            resume=true
            suspended()
            Log.i("PaHub","Iroh lost, resuming socket")
            serial.execute {
                if (!closed) try {dial(relay)} catch (_:Exception){failed("hub_resume",null)}
            }
        } else {
            runCatching {
                socket?.send(edgeJson("t" to "hub.recover","id" to token,"epoch" to epoch,"ack" to rx).toString().toByteArray())
            }
            val delay = minOf(60L, 3L shl minOf(attempt++,5))
            serial.schedule({ if (!closed) runCatching { upgrade() }.onFailure {failed("hub_retry",null)} },delay,TimeUnit.SECONDS)
        }
    }

    private fun count(env:JSONObject,direction:String,n:Int){
        val kind=when{
            env.optString("t").startsWith("media.") || env.optString("t").startsWith("hub.") -> "control"
            env.optString("id").startsWith("file-") || env.optString("path").contains("/files") -> "bulk"
            env.optString("id").startsWith("edge-") -> "events"
            else -> "interactive"
        }
        val key="$path.$kind.$direction"
        bytes[key]=(bytes[key]?:0)+n
    }
    private fun write(b:ByteArray,localOnly:Boolean=false) {
        if (onIroh) checkNotNull(peer).send(b,localOnly) else checkNotNull(socket).send(b)
    }
    private fun emit(seq:Long, body:ByteArray, localOnly:Boolean=false) {
        var offset=0
        do {
            val n=minOf(15982,body.size-offset)
            val last=offset+n==body.size
            write(ByteBuffer.allocate(n+18).put(2).put(if(last) 1.toByte() else 0.toByte())
                .putLong(seq).putLong(rx).put(body,offset,n).array(),localOnly)
            offset+=n
        }while(offset<body.size)
    }

    fun send(env:JSONObject) {
        if (!v2) {
            val data=env.toString().toByteArray()
            count(env,"tx",data.size)
            write(data)
            return
        }
        val encoded=env.optString("bodyB64")
        val data=if(encoded.isEmpty())env.toString().toByteArray() else {
            val copy=JSONObject(env.toString())
            copy.remove("bodyB64")
            (copy.toString()+"\n").toByteArray()+Base64.decode(encoded,Base64.NO_WRAP)
        }
        check(data.size<=8*1024*1024 && pending+data.size<=12*1024*1024)
        pending+=data.size
        unacked[++tx]=data
        val id=env.optString("id")
        if(id.startsWith("file-") || id.startsWith("ext-") || env.optString("t")=="media.input")transientRequests.add(tx)
        if (!resume) {
            count(env,"tx",data.size)
            try {emit(tx,data,id.startsWith("file-local-") || id.startsWith("ext-local-"))} catch (e:Exception) {
                if (!onIroh) throw e
                lost(peer!!.id)
            }
        }
    }

    private fun confirm(n:Long) {
        check(n<=tx)
        val it=unacked.iterator()
        while(it.hasNext()){
            val e=it.next()
            if(e.key>n)break
            transientRequests.remove(e.key)
            pending-=e.value.size
            it.remove()
        }
    }
    private fun packet(b:ByteArray,iroh:Boolean) {
        if(closed)return
        if (b.first()!=2.toByte()) {
            val env=JSONObject(String(b,Charsets.UTF_8))
            when(env.optString("t")){
                "hub.ready" -> {
                    check(env.getLong("epoch")==epoch+1)
                    if(v2)check(token==env.getString("id"))
                    token=env.getString("id")
                    epoch++
                    onIroh=iroh
                    reason=when{iroh -> if(path=="iroh-direct")"Iroh 直连就绪" else "Iroh 中继就绪";resume -> "原路径断开，已恢复";else -> "初始连接"}
                    resume=false
                    partial.reset()
                    confirm(env.optLong("ack"))
                    PaCallRuntime.transport(onIroh)
                    if(onIroh) {
                        if (watching != null) peer?.subscribe()
                        attempt=0
                        socket?.cancel()
                        socket=null
                    }
                    Log.i("PaHub","active=$path epoch=$epoch")
                    // Re-offer outstanding file operations from disk and settle RPCs
                    // as unknown. Never replay a call across permission changes.
                    if(transientRequests.isNotEmpty())suspended()
                    emit(0,byteArrayOf())
                    for((seq,data) in unacked){
                        if(seq in transientRequests)emit(seq,"""{"t":"hub.skip"}""".toByteArray())
                        else emit(seq,data)
                    }
                    changed()
                    if(!onIroh)upgrade()
                }
                "hub.reset" -> failed("hub_reset",null)
                else -> received(env)
            }
            return
        }
        check(v2 && iroh==onIroh && b.size in 18..16000)
        val frame=ByteBuffer.wrap(b)
        frame.position(2)
        val seq=frame.long
        confirm(frame.long)
        if(seq==0L)return
        check(seq<=rx+1)
        if(seq<=rx){emit(0,byteArrayOf());return}
        check(partial.size()+b.size-18<=8*1024*1024)
        partial.write(b,18,b.size-18)
        if(b[1]==0.toByte())return
        rx=seq
        val data=partial.toByteArray()
        partial.reset()
        val i=data.indexOf(10.toByte())
        val env=JSONObject(String(data,0,if(i<0)data.size else i,Charsets.UTF_8))
        if(i>=0)env.put("bodyB64",Base64.encodeToString(data,i+1,data.size-i-1,Base64.NO_WRAP))
        count(env,"rx",data.size)
        try {emit(0,byteArrayOf())} catch(e:Exception){rx--;throw e}
        when (env.optString("t")) {
            "hub.skip" -> return
            "media.probe" -> return send(edgeJson("t" to "media.pong", "id" to env.getString("id")))
            "media.opened" -> if (env.optString("kind") == "browser") {
                watching = env.getString("sessionId")
                if (onIroh) peer?.subscribe()
            }
            "media.close" -> if (env.optString("sessionId") == watching) watching = null
        }
        if(env.optString("t")=="hub.status"){
            val entries=env.optJSONObject("headers")
            media=entries?.keys()?.asSequence()?.associateWith{entries.getString(it)}?:emptyMap()
            return
        }
        val id=env.optString("sessionId").ifEmpty{env.optString("id")}
        if(id.startsWith("hub-") && env.optString("t").startsWith("hub.iroh.")) {
            peer?.takeIf{it.id==id}?.handle(env)
        } else received(env)
    }

    fun cancel(){
        if (closed)return
        closed=true
        PaCallRuntime.transport(false)
        if (v2 && !resume)runCatching{send(edgeJson("t" to "hub.end"))}
        peer?.close()
        peer=null
        socket?.cancel()
        socket=null
    }
}

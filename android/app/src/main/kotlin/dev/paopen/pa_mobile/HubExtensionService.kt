package dev.paopen.pa_mobile

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.*
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.Executor
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Explicit bound IPC. Authorize the actual Binder uid, never a caller-supplied app name. */
class HubExtensionService:Service() {
    private val receiver=Messenger(Handler(Looper.getMainLooper()) { msg->
        val reply=msg.replyTo ?: return@Handler true
        val uid=msg.sendingUid
        val call=runCatching {
            val pkg=packageManager.getPackagesForUid(uid)?.singleOrNull() ?: error("identity")
            val raw=msg.data.getString("json") ?: error("missing-request")
            require(raw.toByteArray().size<=24576)
            @Suppress("DEPRECATION")
            val fd=msg.data.getParcelable<ParcelFileDescriptor>("file")
            Triple(pkg,JSONObject(raw),fd)
        }.getOrNull()
        if(call!=null){
            val runtime=PaRuntime.runtime(this)
            if(!runtime.active)runtime.recover()
            runtime.extensions.request(uid,call.first,call.second,call.third,reply)
        }
        true
    })
    override fun onBind(intent:Intent)=receiver.binder
}

internal class HubExtensions(private val app:Context,private val serial:ScheduledThreadPoolExecutor,
    private val io:Executor,private val files:HubFiles,private val send:(JSONObject)->Boolean) {
    private val prefs=app.getSharedPreferences("pa_extensions",Context.MODE_PRIVATE)
    private val grants=mutableMapOf<String,JSONObject>()
    private var pair:JSONObject?=null
    private val handlers=mutableMapOf<String,Messenger>()
    private val replies=mutableMapOf<String,(JSONObject)->Unit>()
    private val subscriptions=mutableMapOf<String,Messenger>()
    private val offers=mutableMapOf<String,JSONObject>()
    private var online=false
    private var polling=false
    private val valid=Regex("[A-Za-z0-9._-]{1,100}")
    init {
        files.allowed={id,download->grants[id]?.let { authorized(it,if(download)"file.receive" else "file.send") }==true}
        files.usable={id->grants[id]?.let(::usable)==true}
    }

    @Suppress("DEPRECATION")
    private fun identity(name:String):String {
        val pm=app.packageManager
        val pkg=if(Build.VERSION.SDK_INT>=28)pm.getPackageInfo(name,PackageManager.GET_SIGNING_CERTIFICATES)
            else pm.getPackageInfo(name,PackageManager.GET_SIGNATURES)
        val signatures=if(Build.VERSION.SDK_INT>=28)pkg.signingInfo?.apkContentsSigners else pkg.signatures
        return pkg.firstInstallTime.toString()+":"+checkNotNull(signatures).joinToString(","){it.toCharsString()}
    }
    fun bind(value:JSONObject?){
        disconnect()
        pair=value
        grants.clear();handlers.clear();subscriptions.clear();offers.clear()
        val scope=value?.getString("scope")?:return
        for((k,v) in prefs.all){
            val spec=JSONObject(v as String)
            if(spec.optString("scope")==scope){
                if(!spec.has("lease")){
                    spec.put("lease",UUID.randomUUID().toString())
                    prefs.edit().putString(k,spec.toString()).apply()
                }
                grants[k]=spec
            }else prefs.edit().remove(k).apply()
        }
    }
    private fun authorized(g:JSONObject,capability:String):Boolean {
        if(!g.optBoolean("allowed")||g.optLong("until")<System.currentTimeMillis())return false
        if(g.optBoolean("once") && capability !in setOf("file.send","relay","cellular","background"))return false
        if(capability !in g.getString("permissions").split(", "))return false
        val pkg=g.getString("app")
        return runCatching{identity(pkg)==g.getString("identity")}.getOrDefault(false)
    }
    private fun installed(g:JSONObject)=runCatching{ identity(g.getString("app"))==g.getString("identity") }.getOrDefault(false)
    fun list()=grants.filterValues(::installed).map{(id,g)->
        mapOf("id" to id,"app" to g.getString("app"),"permissions" to g.getString("permissions"),
            "description" to g.optString("description"),"once" to g.optBoolean("once"),"allowed" to (g.optBoolean("allowed")&&g.optLong("until")>=System.currentTimeMillis()))
    }
    fun grant(id:String,allow:Boolean,ttl:Long){
        check(PaRuntime.visibleActivity!=null)
        val g=checkNotNull(grants[id])
        if(allow)check(installed(g))
        // File jobs carry the grant key as their owner. Rotate that key together
        // with the remote lease so re-granting never revives old paused jobs.
        val next=if(allow)UUID.randomUUID().toString() else id
        val replacement=JSONObject(g.toString())
        replacement.put("once",ttl<0).put("lease",next)
        replacement.remove("usedBy")
        replacement.put("allowed",allow).put("until",if(ttl>0)System.currentTimeMillis()+ttl else Long.MAX_VALUE)
        check(prefs.edit().remove(id).putString(next,replacement.toString()).commit())
        grants.remove(id)
        grants[next]=replacement
        handlers.keys.removeAll { it.startsWith("$id:") }
        offers.keys.removeAll { it.startsWith("$id:") }
        subscriptions.remove(id)
        files.revoke(id)
    }
    private fun respond(to:Messenger,body:JSONObject,fd:ParcelFileDescriptor?=null){
        val message=Message.obtain()
        message.data=Bundle().apply{
            putString("json",body.toString())
            if(fd!=null)putParcelable("file",fd)
        }
        try{to.send(message)}catch(_:RemoteException){}finally{fd?.close()}
    }
    fun request(uid:Int,pkg:String,input:JSONObject,descriptor:ParcelFileDescriptor?,to:Messenger) {
        serial.execute {
            val id=input.optString("id")
            val op=input.optString("op")
            var fd=descriptor
            fun reply(body:JSONObject){respond(to,body.put("id",id))}
            fun reject(msg:String)=reply(edgeJson("error" to msg))
            try{
                val binding=pair?:return@execute reject("not_paired")
                check(app.packageManager.getPackagesForUid(uid)?.singleOrNull()==pkg)
                require(input.optInt("v")==1 && valid.matches(id))
                val signer=identity(pkg)
                val row=grants.entries.firstOrNull {it.value.optString("app")==pkg && it.value.optString("identity")==signer}
                if(op=="requestGrant"){
                    for ((oldID,old) in grants.toMap()){
                        if(old.optString("app")==pkg && old.optString("identity")!=signer){
                            grants.remove(oldID)
                            prefs.edit().remove(oldID).apply()
                            files.revoke(oldID)
                        }
                    }
                    val permissions=input.getJSONArray("permissions")
                    require(permissions.length() in 1..16)
                    val caps=(0 until permissions.length()).map{permissions.getString(it)}.distinct().sorted()
                    require(caps.all{it in setOf("file.send","file.receive","background","cellular","relay","videoOnly") ||
                        (it.substringBefore(':') in setOf("event","call","serve","stream") && it.contains(':') && valid.matches(it.substringAfter(':')))})
                    val policy=caps.joinToString(", ")
                    if(row!=null && !row.value.optBoolean("once") && row.value.optString("permissions")==policy && authorized(row.value,caps.first())){
                        reply(edgeJson("state" to "granted"));return@execute
                    }
                    if(row!=null){
                        if(row.value.optBoolean("allowed") && row.value.optLong("until")>=System.currentTimeMillis())return@execute reject("revoke_before_change")
                        grants.remove(row.key);prefs.edit().remove(row.key).apply()
                        files.revoke(row.key)
                    }
                    val owner=UUID.randomUUID().toString()
                    val spec=edgeJson("app" to pkg,"identity" to signer,"scope" to binding.getString("scope"),
                        "permissions" to policy,"allowed" to false,"description" to
                        (input.optString("purpose").take(120)+"\n当前配对电脑 · 文件每次最多 1 GiB，每日 2 GiB。后台、蜂窝和中继需单独授权。"))
                    grants[owner]=spec;prefs.edit().putString(owner,spec.toString()).apply()
                    reply(edgeJson("state" to "pending"));return@execute
                }
                val g=row?.value?:return@execute reject("denied")
                val owner=row.key
                if(op=="capabilities"){
                    reply(edgeJson("allowed" to (g.optBoolean("allowed")&&g.optLong("until")>=System.currentTimeMillis()),
                        "permissions" to g.optString("permissions")));return@execute
                }
                val method=input.optString("method","default")
                require(valid.matches(method))
                val cap=when(op){
                    "file.send"->"file.send"
                    "file.accept","file.read"->"file.receive"
                    "cancel","status","subscribe"->if(authorized(g,"file.send"))"file.send" else "file.receive"
                    "event.publish"->"event:$method"
                    "service.call","service.status","service.cancel"->"call:$method"
                    "service.register","reply"->"serve:$method"
                    "stream.open","stream.write","stream.close"->"stream:$method"
                    else->return@execute reject("unknown_method")
                }
                if(!authorized(g,cap))return@execute reject("denied")
                if(PaRuntime.visibleActivity==null&&!authorized(g,"background"))return@execute reject("foreground_required")
                if(op=="file.send"){
                    if("videoOnly" in g.getString("permissions").split(", ") && !input.optString("mime").startsWith("video/"))return@execute reject("media_type")
                    if(g.optBoolean("once")){
                        val used=g.optString("usedBy")
                        if(used.isNotEmpty())return@execute reject("consumed")
                        g.put("usedBy",id)
                        prefs.edit().putString(owner,g.toString()).commit()
                    }
                    val stream=ParcelFileDescriptor.AutoCloseInputStream(checkNotNull(fd))
                    fd=null
                    val scope=binding.getString("scope")
                    val initialLease=g.getString("lease")
                    val job=edgeJson("scope" to scope,"destination" to "device.inbox",
                        "directOnly" to !authorized(g,"relay"),"wifiOnly" to !authorized(g,"cellular"),"source" to id)
                    io.execute{
                        val staged=runCatching{files.stage(stream)}
                        serial.execute {
                            val part=staged.getOrNull()?:return@execute reject("staging_failed")
                            part.put("name",input.optString("name","file").take(128)).put("mime",input.optString("mime","application/octet-stream"))
                            job.put("parts",JSONArray().put(part))
                            if(grants[owner]!==g || g.optString("lease")!=initialLease || !authorized(g,cap)){
                                files.discard(job)
                                reject("revoked")
                            }else{
                                val result=runCatching{files.queue(job,owner)}
                                result.fold({reply(edgeJson("task" to it,"state" to "staged"))},{reject("quota")})
                            }
                        }
                    }
                    return@execute
                }
                if(op=="file.accept"){
                    val offer=offers.remove("$owner:"+input.getString("request"))?:return@execute reject("not_offered")
                    val task=files.queue(edgeJson("scope" to binding.getString("scope"),"download" to offer.getString("fileId"),
                        "destination" to "extension.$pkg","name" to offer.getString("name"),"size" to offer.getLong("size"),
                        "mime" to offer.optString("mime","application/octet-stream"),
                        "directOnly" to !authorized(g,"relay"),"wifiOnly" to !authorized(g,"cellular")),owner)
                    reply(edgeJson("task" to task));return@execute
                }
                if(op=="file.read"){
                    val file=files.completed(input.getString("task"),owner).first
                    respond(to,edgeJson("id" to id,"ok" to true),ParcelFileDescriptor.open(file,ParcelFileDescriptor.MODE_READ_ONLY))
                    return@execute
                }
                if(op=="status"||op=="subscribe"||op=="cancel"){
                    if(op=="cancel")files.action(input.getString("task"),"cancel",owner)
                    if(op=="subscribe"){subscriptions[owner]=to;schedule()}
                    reply(edgeJson("tasks" to files.list(owner)));return@execute
                }
                if(op=="service.register"){
                    handlers["$owner:$method"]=to;schedule()
                    reply(edgeJson("ok" to true));return@execute
                }
                if(!usable(g))return@execute reject("offline_or_restricted")
                val payload=edgeJson("op" to op,"app" to pkg,"method" to method,"data" to input.opt("data"),
                    "id" to id,"stream" to input.opt("stream"),"seq" to input.opt("seq"),
                    "request" to input.opt("request"),"deadline" to input.opt("deadline"),"rate" to input.opt("rate"))
                val lease=g.optString("lease")
                post(payload,g){answer->if(grants[owner]===g&&lease==g.optString("lease")&&authorized(g,cap)&&usable(g))reply(answer)else reject("revoked")}
            }catch(_:Exception){reject("invalid")}
            finally{fd?.close()}
        }
    }
    fun online(){online=true;schedule()}
    fun disconnect(){
        online=false
        val outstanding=replies.values.toList()
        replies.clear()
        outstanding.forEach{it(edgeJson("error" to "outcome_unknown"))}
    }
    private fun usable(g:JSONObject)=online && (!files.metered||authorized(g,"cellular")) &&
        (!files.route.endsWith("relay")||authorized(g,"relay")) && (PaRuntime.visibleActivity!=null||authorized(g,"background"))
    private fun schedule(){
        if(polling||!online||handlers.isEmpty()&&subscriptions.isEmpty())return
        polling=true
        serial.schedule({
            polling=false
            if(online){
                for((owner,to) in subscriptions.toMap()){
                    val g=grants[owner]?:continue
                    if(!to.binder.isBinderAlive || (!authorized(g,"file.send")&&!authorized(g,"file.receive")))subscriptions.remove(owner)
                    else respond(to,edgeJson("op" to "status","tasks" to files.list(owner)))
                }
                for((key,to) in handlers.toMap()){
                    val owner=key.substringBefore(':');val method=key.substringAfter(':')
                    val spec=grants[owner]?:continue
                    if(!to.binder.isBinderAlive||!authorized(spec,"serve:$method")){handlers.remove(key);continue}
                    if(!usable(spec))continue
                    val lease=spec.optString("lease")
                    post(edgeJson("id" to UUID.randomUUID().toString(),"app" to spec.getString("app"),"op" to "poll","method" to method),spec){msg->
                        if(msg.has("request")&&msg.optLong("expires")>System.currentTimeMillis() && usable(spec) && lease==spec.optString("lease") && handlers[key]===to&&authorized(spec,"serve:$method")){
                            if(method=="file.offer"&&msg.optJSONObject("data")!=null&&authorized(spec,"file.receive"))
                                offers["$owner:"+msg.getString("request")]=msg.getJSONObject("data")
                            respond(to,msg.put("op","call"))
                        }
                    }
                }
                schedule()
            }
        },3,TimeUnit.SECONDS)
    }
    private fun post(body:JSONObject,spec:JSONObject,callback:(JSONObject)->Unit){
        if(replies.size>=32){callback(edgeJson("error" to "busy"));return}
        val id=(if(authorized(spec,"relay"))"ext-" else "ext-local-")+UUID.randomUUID()
        body.put("owner",spec.getString("lease"))
        val headers=edgeJson("Authorization" to ("Bearer "+pair!!.getString("token")),"Content-Type" to "application/json")
        replies[id]=callback
        if(!send(edgeJson("t" to "http.req","id" to id,"method" to "POST","path" to "/pa-app/mobile/extension",
            "headers" to headers,"bodyB64" to Base64.encodeToString(body.toString().toByteArray(),Base64.NO_WRAP)))){
            replies.remove(id)?.invoke(edgeJson("error" to "outcome_unknown"))
        }
        serial.schedule({replies.remove(id)?.invoke(edgeJson("error" to "timeout"))},12,TimeUnit.SECONDS)
    }
    fun receive(env:JSONObject):Boolean{
        val id=env.optString("id")
        if(!id.startsWith("ext-"))return false
        val done=replies.remove(id)?:return true
        if(env.optString("reason")=="direct-required"){
            done(edgeJson("error" to "outcome_unknown"))
            return true
        }
        val result=runCatching{JSONObject(String(Base64.decode(env.getString("bodyB64"),Base64.NO_WRAP)))}.getOrNull()
        done(if(env.optInt("status")==200&&result!=null)result else edgeJson("error" to "unavailable"))
        return true
    }
}

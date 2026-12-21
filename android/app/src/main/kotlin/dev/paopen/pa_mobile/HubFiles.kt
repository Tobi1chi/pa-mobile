package dev.paopen.pa_mobile

import android.content.Context
import android.net.Uri
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.io.RandomAccessFile
import java.util.UUID
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Private immutable staging and durable progress, independent of Activity and socket lifetime.
 * One block is outstanding at a time. The next block yields to control traffic. */
internal class HubFiles(
    private val app:Context,
    private val serial:ScheduledThreadPoolExecutor,
    private val dispatch:(JSONObject)->Boolean,
    private val publish:(JSONObject,Map<String,String>)->Unit
) {
    private val db = app.getSharedPreferences("hub_files",Context.MODE_PRIVATE)
    private val root=File(app.filesDir,"hub").apply { mkdirs() }
    private val jobs=linkedMapOf<String,JSONObject>()
    private var scope:String?=null
    private var pair:JSONObject?=null
    private var request=""
    private var current:JSONObject?=null
    private var command=""
    private var lastJob=""
    private val policy=app.getSharedPreferences("pa_hub",Context.MODE_PRIVATE)
    private var offered=""
    private var ready=false
    var route="offline"
    var allowed:(String,Boolean)->Boolean={_,_->true}
    var usable:(String)->Boolean={true}
    val metered get()=app.getSystemService(android.net.ConnectivityManager::class.java).isActiveNetworkMetered
    private val waiting get()=jobs.values.filter { it.optString("state") in setOf("queued","sending","cancelling","waiting") }
    val idle get()=waiting.isEmpty()
    fun bind(value:JSONObject?) {
        disconnect()
        jobs.clear()
        pair=value
        scope=value?.getString("scope")
        for((key,raw) in db.all){
            val job=JSONObject(raw as String)
            if(scope!=null && job.optString("scope")==scope){
                if(job.optString("state")=="cancel_pending")job.put("state","cancelling")
                jobs[key]=job
            }
            else { cleanup(job);db.edit().remove(key).apply() }
        }
    }
    private fun parts(job:JSONObject)=job.getJSONArray("parts")
    private fun cleanup(job:JSONObject) {
        val items=parts(job)
        for(i in 0 until items.length())File(root,items.getJSONObject(i).getString("id")).delete()
    }
    private fun save(job:JSONObject,state:String=job.getString("state")){
        job.put("state",state)
        val id=job.getString("id")
        jobs[id]=job
        check(db.edit().putString(id,job.toString()).commit())
    }
    fun discard(job:JSONObject)=cleanup(job)
    fun disconnect(){
        ready=false;request="";current=null;offered=""
    }
    fun online(){
        ready=true
        pump()
    }
    fun stage(source:InputStream):JSONObject{
        val id=UUID.randomUUID().toString()
        val file=File(root,id)
        var success=false
        try{
            source.use { input->
                file.outputStream().use {out->
                    val buffer=ByteArray(65536)
                    var size=0L
                    while(true){
                        val n=input.read(buffer)
                        if(n<0)break
                        size+=n
                        require(size<=1073741824){"too_large"}
                        out.write(buffer,0,n)
                    }
                    out.fd.sync()
                }
            }
            success=true
            return edgeJson("id" to id,"size" to file.length(),"offset" to 0L)
        }finally{if(!success)file.delete()}
    }
    fun stageLocal(args:JSONObject):JSONObject{
        val items=args.getJSONArray("parts")
        require(items.length() in 1..20)
        val staged=JSONArray()
        try{
            for(i in 0 until items.length()){
                val meta=items.getJSONObject(i)
                val part=stage(File(meta.getString("path")).inputStream())
                staged.put(part.put("name",meta.optString("name","file")).put("mime",meta.optString("mime","application/octet-stream")))
            }
            return args.put("parts",staged)
        }catch(e:Exception){cleanup(edgeJson("parts" to staged));throw e}
    }
    fun queue(job:JSONObject,owner:String=""):String{
        if(scope==null||job.optString("scope")!=scope){
            if(!job.has("download"))cleanup(job)
            error("pairing_changed")
        }
        if(owner.isNotEmpty() && !job.has("download")){
            val recent=jobs.values.filter{it.optString("owner")==owner&&it.getLong("created")>System.currentTimeMillis()-86400000L}
            val previous=recent.firstOrNull{it.optString("source")==job.optString("source")}
            if(previous!=null){cleanup(job);return previous.getString("id")}
            val total=recent.sumOf{parts(it).getJSONObject(0).getLong("size")}
            if(total+parts(job).getJSONObject(0).getLong("size")>2147483648L){
                cleanup(job);error("quota")
            }
        }
        val id=UUID.randomUUID().toString()
        if(job.has("download")){
            require(job.getLong("size") in 0..1073741824L)
            require(job.getString("download").matches(Regex("[A-Za-z0-9_-]{1,64}")))
            job.put("parts",JSONArray().put(edgeJson("id" to id,"offset" to 0,"size" to job.getLong("size"),
                "name" to job.optString("name"),"mime" to job.optString("mime"))))
        }
        job.put("id",id).put("owner",owner).put("index",0).put("created",System.currentTimeMillis())
        save(job,"queued")
        pump()
        return id
    }
    fun list(owner:String?=null):JSONArray{
        val result=JSONArray()
        for(j in jobs.values.sortedByDescending{it.getLong("created")}){
            if(owner!=null && j.optString("owner")!=owner)continue
            val files=parts(j)
            var size=0L;var done=0L
            for(i in 0 until files.length()){
                size+=files.getJSONObject(i).getLong("size")
                done+=files.getJSONObject(i).getLong("offset")
            }
            val first=files.getJSONObject(0)
            result.put(edgeJson("id" to j.getString("id"),"name" to first.optString("name"),"size" to size,
                "progress" to done,"state" to j.optString("state"),"error" to j.optString("error"),
                "destination" to j.optString("destination"),"owner" to j.optString("owner"),
                "download" to j.has("download"),"ref" to first.optString("ref")))
        }
        return result
    }
    fun completed(id:String,owner:String?=null):Pair<File,String>{
        val j=checkNotNull(jobs[id])
        check(owner==null||j.optString("owner")==owner)
        check(j.has("download") && j.getString("state")=="committed")
        return File(root,id) to j.optString("mime","application/octet-stream")
    }
    fun revoke(owner:String){
        for(job in jobs.values.filter{it.optString("owner")==owner})action(job.getString("id"),"cancel",owner)
    }
    fun action(id:String,op:String,owner:String?=null){
        val job=checkNotNull(jobs[id])
        check(owner==null || owner==job.optString("owner"))
        if(op=="clear"){
            check(owner==null && job.optString("owner")=="" && job.getString("state") in setOf("committed","cancelled"))
            if(job.optString("destination")!="pa.chat")cleanup(job)
            jobs.remove(id)
            db.edit().remove(id).apply()
            return
        }
        if(job.getString("state") in setOf("cancelled","committed","cancelling","cancel_pending"))return
        when(op){
            "pause" -> save(job,"paused")
            "cancel" -> {
                cleanup(job)
                save(job,if(job.has("download")||job.getInt("index")==parts(job).length())"cancelled" else "cancelling")
            }
            "resume" -> {job.remove("error");save(job,"queued")}
            else -> error("unknown_action")
        }
        if(current===job)offered=""
        pump()
    }

    private fun finish(job:JSONObject){
        if(job.optString("destination")=="pa.chat"){
            val refs=JSONArray();val local=mutableMapOf<String,String>()
            val files=parts(job)
            for(i in 0 until files.length()){
                val part=files.getJSONObject(i)
                val mime=part.getString("mime")
                val kind=when {mime.startsWith("image/")->"image";mime.startsWith("audio/")->"voice";else->"file"}
                val ref=part.getString("ref")
                refs.put(edgeJson("id" to ref,"name" to part.optString("name"),"mime" to mime,"kind" to kind))
                local[ref]=File(root,part.getString("id")).path
            }
            publish(job.getJSONObject("message").put("attachments",refs),local)
        } else if(!job.has("download"))cleanup(job)
        save(job,"committed")
    }
    private fun fail(job:JSONObject,reason:String){
        offered=""
        job.put("error",reason)
        save(job,"failed")
    }
    private fun pump(){
        if(!ready || request!="")return
        val candidates=waiting
        val cursor=candidates.indexOfFirst{it.optString("id")==lastJob}+1
        val job=(candidates.drop(cursor)+candidates.take(cursor)).firstOrNull{j->
            if(j.optString("state")=="cancelling")return@firstOrNull !(route.endsWith("relay") && j.optBoolean("directOnly"))
            val owner=j.optString("owner")
            if(owner!=""&&!allowed(owner,j.has("download"))){cleanup(j);save(j,"cancelled");return@firstOrNull false}
            val reason=when{
                route.endsWith("relay") && (j.optBoolean("directOnly") || !policy.getBoolean("allowRelay",true))->"relay"
                metered && (j.optBoolean("wifiOnly") || !policy.getBoolean("allowMetered",true))->"metered"
                owner!=""&&!usable(owner)->"foreground"
                else->""
            }
            if(reason!=""){
                if(j.optString("state")!="waiting" || j.optString("error")!=reason)save(j.put("error",reason),"waiting")
                return@firstOrNull false
            }
            true
        }?:return
        job.remove("error")
        try { step(job) } catch (_:Exception){fail(job,"io");serial.execute(::pump)}
    }
    private fun step(job:JSONObject){
        val index=job.getInt("index")
        if(index==parts(job).length()){
            finish(job);serial.execute(::pump);return
        }
        val p=parts(job).getJSONObject(index)
        val id=p.getString("id")
        val start=p.getLong("offset")
        val size=p.getLong("size")
        val headers=edgeJson("Authorization" to ("Bearer "+pair!!.getString("token")))
        val download=job.has("download")
        val path=if(download) "/pa-app/files/"+job.getString("download") else "/pa-app/files/hub/$id"
        val rid=(if(job.optBoolean("directOnly") || !policy.getBoolean("allowRelay",true)) "file-local-" else "file-")+UUID.randomUUID()
        val env=edgeJson("t" to "http.req","id" to rid,"path" to path,"headers" to headers)
        if(job.optString("state")=="cancelling")command="DELETE"
        else {
            save(job,"sending")
            command=when{
                download -> {
                    if(size>0)headers.put("Range","bytes=$start-${minOf(size-1,start+262143)}")
                    "GET"
                }
                offered!=id -> {
                    headers.put("X-File-Size",size.toString()).put("X-File-Name",Uri.encode(p.optString("name")))
                        .put("Content-Type",p.getString("mime")).put("X-File-Destination",job.getString("destination"))
                    "POST"
                }
                else -> {
                    val bytes=ByteArray(minOf(size-start,262144L).toInt())
                    RandomAccessFile(File(root,id),"r").use{it.seek(start);it.readFully(bytes)}
                    headers.put("X-File-Offset",start.toString())
                    env.put("bodyB64",Base64.encodeToString(bytes,Base64.NO_WRAP))
                    "PUT"
                }
            }
        }
        request=rid;current=job
        if(!dispatch(env.put("method",command))){disconnect();return}
        serial.schedule({
            if(request==rid){
                request="";current=null;offered=""
                if(job.optString("state")=="sending")fail(job,"timeout")
                else if(command=="DELETE")job.put("error","timeout")
                pump()
            }
        },30,TimeUnit.SECONDS)
    }
    fun receive(env:JSONObject):Boolean{
        if(!env.optString("id").startsWith("file-"))return false
        if(request!=env.getString("id"))return true
        val job=current?:return true
        current=null;request=""
        if(env.optString("reason")=="direct-required"){
            offered=""
            if(job.optString("state")=="sending")save(job.put("error","relay"),"waiting")
            serial.schedule(::pump, 2, TimeUnit.SECONDS)
            return true
        }
        try{reply(job,env)}catch (_:Exception){fail(job,"io")}
        serial.execute(::pump)
        return true
    }
    private fun reply(job:JSONObject,env:JSONObject){
        val status=env.optInt("status")
        val raw=Base64.decode(env.optString("bodyB64"),Base64.NO_WRAP)
        if(command=="DELETE"){
            if(status in listOf(200,404,410)){
                val done=status==200 && JSONObject(String(raw)).optString("state")=="committed"
                save(job,if(done)"committed" else "cancelled")
            }else{
                save(job.put("error","http_$status"),"cancel_pending")
                serial.schedule({if(job.optString("state")=="cancel_pending"){save(job,"cancelling");pump()}},5,TimeUnit.SECONDS)
            }
            return
        }
        if(job.optString("state") in setOf("paused","cancelling","cancelled"))return
        if(status !in listOf(200,206)){fail(job,"http_$status");return}
        val i=job.getInt("index")
        val p=parts(job).getJSONObject(i)
        val id=p.getString("id")
        val size=p.getLong("size")
        val complete=if(command=="GET"){
            val start=p.getLong("offset")
            check(start+raw.size<=size && (raw.isNotEmpty()||size==0L))
            if(size>0)check(status==206 && env.getJSONObject("headers").optString("content-range")=="bytes $start-${start+raw.size-1}/$size")
            RandomAccessFile(File(root,id),"rw").use{check(it.length()>=start);it.seek(start);it.write(raw);it.setLength(start+raw.size);it.fd.sync()}
            p.put("offset",start+raw.size)
            start+raw.size==size
        }else{
            val body=JSONObject(String(raw))
            offered=id
            p.put("offset",body.getLong("offset"))
            p.put("ref",body.getString("id"))
            body.getString("state")=="committed"
        }
        if(command!="POST" || complete) lastJob=job.getString("id")
        if(complete){job.put("index",i+1);offered=""}
        save(job)
    }
}

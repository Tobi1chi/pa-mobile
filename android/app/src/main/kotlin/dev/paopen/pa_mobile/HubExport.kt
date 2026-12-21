package dev.paopen.pa_mobile

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.FileProvider
import java.io.File

internal object HubExport {
    fun deliver(activity:Activity,file:File,mime:String,name:String,action:String){
        if(action=="save" && Build.VERSION.SDK_INT>=29){
            val values=ContentValues().apply{
                put(MediaStore.MediaColumns.DISPLAY_NAME,name)
                put(MediaStore.MediaColumns.MIME_TYPE,mime)
                put(MediaStore.MediaColumns.IS_PENDING,1)
            }
            val resolver=activity.contentResolver
            val uri=checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI,values))
            var saved=false
            try{
                checkNotNull(resolver.openOutputStream(uri)).use{out->file.inputStream().use{it.copyTo(out)}}
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING,0)
                saved=resolver.update(uri,values,null,null)==1
                check(saved)
            }finally{if(!saved)resolver.delete(uri,null,null)}
            return
        }
        val uri=FileProvider.getUriForFile(activity,activity.packageName+".hub",file,name)
        val intent=if(action=="open")Intent(Intent.ACTION_VIEW).setDataAndType(uri,mime)
            else Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM,uri)
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        activity.startActivity(Intent.createChooser(intent,name))
    }
}

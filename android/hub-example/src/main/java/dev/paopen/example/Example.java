package dev.paopen.example;

import dev.paopen.hub.HubClient;
import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import android.widget.*;
import org.json.*;
import java.util.UUID;

/** Small independent client using the public SDK only. */
public final class Example extends Activity implements HubClient.Listener {
    private HubClient hub;
    private TextView log;
    private final String stream = UUID.randomUUID().toString();
    private int seq;
    private interface Action { void run() throws Exception; }
    private void run(Action action) {
        try { action.run(); } catch(Exception e) { show(e.getClass().getSimpleName()); }
    }
    private void show(String text) { log.setText(text + "\n" + log.getText().toString().substring(0,Math.min(600,log.length()))); }
    private void button(LinearLayout root,String title,Action action) {
        Button b=new Button(this); b.setText(title); b.setOnClickListener(v->run(action)); root.addView(b);
    }
    private JSONObject payload() throws JSONException {return new JSONObject().put("method","demo").put("data",new JSONObject().put("sample",42));}
    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        ScrollView scroll=new ScrollView(this);
        LinearLayout root=new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(40,100,40,70);scroll.addView(root);setContentView(scroll);
        hub=new HubClient(this,this);
        button(root,"申请权限",()->hub.request("requestGrant",new JSONObject().put("purpose","演示文件投递和设备通信")
            .put("permissions",new JSONArray("[\"file.send\",\"background\",\"relay\",\"cellular\",\"event:demo\",\"call:demo\",\"serve:demo\",\"stream:demo\"]"))));
        button(root,"发送文件到电脑",()->startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE),7));
        button(root,"查询进度",()->hub.request("status",new JSONObject()));
        button(root,"发布事件",()->hub.request("event.publish",payload()));
        button(root,"注册手机回声服务",()->hub.request("service.register",payload()));
        button(root,"调用电脑服务",()->hub.request("service.call",payload()));
        button(root,"开启短流",()->{seq=0;hub.request("stream.open",payload().put("stream",stream));});
        button(root,"发送一帧",()->hub.request("stream.write",payload().put("stream",stream).put("seq",++seq)));
        button(root,"结束短流",()->hub.request("stream.close",payload().put("stream",stream)));
        log=new TextView(this);root.addView(log);
        if(!hub.connect())show("未安装 PA");
    }
    @Override protected void onActivityResult(int code,int result,Intent data) {
        super.onActivityResult(code,result,data);
        if(code!=7||result!=RESULT_OK||data==null||data.getData()==null)return;
        run(()->{
            var uri=data.getData();
            try(var cursor=getContentResolver().query(uri,new String[]{OpenableColumns.DISPLAY_NAME},null,null,null)){
                String name=cursor!=null&&cursor.moveToFirst()?cursor.getString(0):"file";
                hub.sendFile(uri,name,getContentResolver().getType(uri));
            }
        });
    }
    @Override public void ready(boolean ok){show(ok?"已连接 PA":"已断开");}
    @Override public void receive(JSONObject event,ParcelFileDescriptor fd){
        show(event.toString());
        if("call".equals(event.optString("op")))run(()->hub.request("reply",payload()
            .put("id",event.getString("request")).put("data",event.opt("data"))));
        if(fd!=null)run(fd::close);
    }
    @Override protected void onDestroy(){hub.close();super.onDestroy();}
}

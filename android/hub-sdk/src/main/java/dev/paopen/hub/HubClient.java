package dev.paopen.hub;

import android.content.*;
import android.net.Uri;
import android.os.*;
import org.json.*;
import java.io.IOException;
import java.util.UUID;

/** Local IPC client. Responses and incoming calls arrive on the main looper. */
public final class HubClient implements ServiceConnection, AutoCloseable {
    public interface Listener {
        void ready(boolean connected);
        void receive(JSONObject event, ParcelFileDescriptor file);
    }
    private final Context context;
    private final Listener listener;
    private final Messenger events;
    private Messenger service;
    private boolean bound;

    public HubClient(Context context, Listener listener) {
        this.context = context.getApplicationContext();
        this.listener = listener;
        events = new Messenger(new Handler(Looper.getMainLooper(), m -> {
            try {
                JSONObject event = new JSONObject(m.getData().getString("json", "{}"));
                listener.receive(event, m.getData().getParcelable("file"));
            } catch (JSONException e) { throw new IllegalStateException(e); }
            return true;
        }));
    }
    public boolean connect() {
        if (bound) return true;
        Intent target = new Intent().setClassName("dev.paopen.pa_mobile", "dev.paopen.pa_mobile.HubExtensionService");
        bound = context.bindService(target, this, Context.BIND_AUTO_CREATE);
        return bound;
    }
    public void onServiceConnected(ComponentName name, IBinder binder) {
        service = new Messenger(binder);
        listener.ready(true);
    }
    public void onServiceDisconnected(ComponentName name) { service = null; listener.ready(false); }
    public void close() {
        if (bound) context.unbindService(this);
        bound = false;
        service = null;
    }
    public String request(String op, JSONObject args) throws JSONException, RemoteException {
        return send(op, args, null);
    }
    public String sendFile(Uri uri, String name, String mime) throws IOException, JSONException, RemoteException {
        try (ParcelFileDescriptor file = context.getContentResolver().openFileDescriptor(uri,"r")) {
            if (file == null) throw new IOException("file unavailable");
            return send("file.send", new JSONObject().put("name",name).put("mime",mime), file);
        }
    }
    private String send(String op, JSONObject args, ParcelFileDescriptor file) throws JSONException, RemoteException {
        if (service == null) throw new IllegalStateException("Hub disconnected");
        String id = args.optString("id", UUID.randomUUID().toString());
        Message msg = Message.obtain();
        msg.replyTo = events;
        Bundle data = new Bundle();
        data.putString("json",args.put("v",1).put("op",op).put("id",id).toString());
        if (file != null) data.putParcelable("file",file);
        msg.setData(data);
        service.send(msg);
        return id;
    }
}

package app.localmusic.android;

import android.content.Context;
import android.net.Uri;
import android.os.*;
import android.webkit.*;
import org.json.*;
import java.util.ArrayDeque;
import java.util.Locale;
import java.util.concurrent.*;
import java.util.function.Consumer;

/** Scripts run in a disposable worker. Only JSON messages cross the boundary, never Java objects. */
final class LXResolver {
    private final Context context;
    private final MusicLibrary.Song song;
    private final Consumer<String> complete;
    private final Handler main=new Handler(Looper.getMainLooper());
    private final ArrayDeque<JSONObject> sources;
    private int requests;
    private ExecutorService pool;
    private WebView web;
    private WebMessagePort port;
    private final Runnable timeout=this::next;

    LXResolver(Context context,MusicLibrary.Song song,Consumer<String> complete){
        this.context=context.getApplicationContext();
        this.song=song;
        this.complete=complete;
        sources=enabledSources(OnlineMusic.sources(context));
    }

    static ArrayDeque<JSONObject> enabledSources(JSONArray saved){
        ArrayDeque<JSONObject> sources=new ArrayDeque<>();
        for(int i=0;i<saved.length();i++){
            JSONObject item=saved.optJSONObject(i);
            if(item!=null&&item.optBoolean("enabled"))sources.add(item);
        }
        return sources;
    }

    boolean hasSources(){return !sources.isEmpty();}

    void next(){
        cancel();
        JSONObject item=sources.poll();
        if(item==null){complete.accept(null);return;}
        requests=0;
        ExecutorService task=pool=Executors.newFixedThreadPool(5);
        main.postDelayed(timeout,25000);
        task.execute(()->{
            try {
                String script=item.has("code")?item.getString("code"):OnlineMusic.download(item.getString("name"));
                String html=OnlineMusic.read(context.getAssets().open("lx.html"));
                String payload=payload(song,script);
                main.post(()->{if(task==pool)launch(html,payload);});
            } catch(Exception e){ main.post(()->{if(task==pool)next();}); }
        });
    }

    static String payload(MusicLibrary.Song song,String code) throws JSONException {
        String[] parts=song.id.split(":",2);
        String source=parts[0],id=parts[1];
        long seconds=song.length/1000;
        String interval=seconds>=3600?String.format(Locale.ROOT,"%d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60)
                :String.format(Locale.ROOT,"%d:%02d",seconds/60,seconds%60);
        JSONObject info=new JSONObject().put("id",id).put("songmid",id).put("name",song.title).put("songName",song.title)
                .put("duration",song.length/1000.0).put("interval",interval)
                .put("title",song.title).put("artist",song.artist).put("singer",song.artist).put("album",song.album);
        switch(source){
            case "kg":info.put("hash",id).put("FileHash",id);break;
            case "tx":info.put("mid",id);break;
            case "kw":info.put("rid",id).put("musicId",id);break;
            default:info.put("songId",id);
        }
        return new JSONObject().put("source",source).put("musicInfo",info).put("script",code).toString();
    }

    private void launch(String html,String payload){
        try {
            WebView view=web=new WebView(context);
            WebSettings settings=view.getSettings();
            settings.setAllowFileAccess(false);
            settings.setAllowContentAccess(false);
            settings.setBlockNetworkLoads(true);
            settings.setJavaScriptEnabled(true);
            view.setWebViewClient(new WebViewClient(){
                @Override public boolean shouldOverrideUrlLoading(WebView v,WebResourceRequest request){return true;}
                @Override public boolean onRenderProcessGone(WebView v,RenderProcessGoneDetail detail){
                    if(v==web)next();
                    return true;
                }
                @Override public void onPageFinished(WebView v,String url){
                    if(v!=web||port!=null)return;
                    WebMessagePort[] pair=v.createWebMessageChannel();
                    port=pair[0];
                    port.setWebMessageCallback(new WebMessagePort.WebMessageCallback(){
                        @Override public void onMessage(WebMessagePort p,WebMessage message){
                            if(p==port)receive(message.getData());
                        }
                    });
                    v.postWebMessage(new WebMessage(payload,new WebMessagePort[]{pair[1]}),Uri.EMPTY);
                }
            });
            view.loadDataWithBaseURL("https://vsound.invalid/",html,"text/html","UTF-8",null);
        } catch(RuntimeException e){next();}
    }

    private void receive(String data){
        try {
            if(data==null||data.length()>131072)throw new JSONException("Invalid message");
            JSONObject message=new JSONObject(data);
            if(!message.has("id")){
                String url=message.optString("link");
                if(!OnlineMusic.https(url)){next();return;}
                cancel();complete.accept(url);return;
            }
            if(++requests>100){next();return;}
            int id=message.getInt("id");
            ExecutorService task=pool;
            task.execute(()->{
                JSONObject reply=new JSONObject();
                try {
                    reply.put("id",id);
                    reply.put("response",OnlineMusic.request(message.getString("url"),message.getJSONObject("options")));
                } catch(Exception ignored){}
                main.post(()->{if(pool==task&&port!=null)port.postMessage(new WebMessage(reply.toString()));});
            });
        } catch(JSONException e){next();}
    }

    void cancel(){
        main.removeCallbacks(timeout);
        if(pool!=null){pool.shutdownNow();pool=null;}
        if(port!=null){port.close();port=null;}
        if(web!=null){web.destroy();web=null;}
    }
}

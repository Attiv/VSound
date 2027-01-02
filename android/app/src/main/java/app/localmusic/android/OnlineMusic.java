package app.localmusic.android;

import android.content.Context;
import org.json.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.net.ssl.HttpsURLConnection;

final class OnlineMusic {
    static final String[] PLATFORMS={"wy","tx","kw","kg"};
    static final int LIMIT=2*1024*1024;
    private static final Pattern ENTITY=Pattern.compile("&#(x[0-9a-fA-F]+|[0-9]+);");
    private static final String[] DEFAULTS={
        "https://raw.githubusercontent.com/Lingeng27/lx-music-1010-source/main/1010-mobile.js",
        "https://gcore.jsdelivr.net/gh/liuyunss/LX-source@master/juhe.js",
        "https://raw.githubusercontent.com/dialen2/lx-music-source/main/lx-source.js"
    };

    static boolean https(String value) {
        if(value==null)return false;
        try {
            URI uri=new URI(value);
            return "https".equalsIgnoreCase(uri.getScheme()) && uri.getHost()!=null && uri.getUserInfo()==null;
        } catch(URISyntaxException e){return false;}
    }

    static JSONArray sources(Context context) {
        String saved=context.getSharedPreferences("online",0).getString("sources",null);
        JSONArray list=new JSONArray();
        try {
            if(saved!=null)return new JSONArray(saved);
            for(String link:DEFAULTS)list.put(new JSONObject().put("name",link).put("enabled",true));
        } catch(JSONException ignored){}
        return list;
    }

    private static void save(Context context,JSONArray list){
        context.getSharedPreferences("online",0).edit().putString("sources",list.toString()).apply();
    }

    static synchronized boolean addSource(Context context,String name,String code){
        JSONArray next=insertSource(sources(context),name,code);
        if(next==null)return false;
        save(context,next);return true;
    }

    // Apply edits to the latest list so an import finishing in the background is not overwritten.
    static synchronized boolean editSource(Context context,String name,Boolean enabled){
        JSONArray list=sources(context);
        for(int i=0;i<list.length();i++){
            JSONObject item=list.optJSONObject(i);
            if(item==null||!name.equals(item.optString("name")))continue;
            try{
                if(enabled==null)list.remove(i);else item.put("enabled",enabled.booleanValue());
                save(context,list);return true;
            }catch(JSONException e){return false;}
        }
        return false;
    }

    static JSONArray insertSource(JSONArray old,String name,String code){
        JSONArray next=new JSONArray();
        try{
            next.put(new JSONObject().put("name",name).put("enabled",true).put("code",code));
            for(int i=0;i<old.length();i++){
                JSONObject item=old.getJSONObject(i);
                if(name.equals(item.getString("name")))return null;
                next.put(item);
            }
            return next;
        }catch(JSONException e){return null;}
    }

    static ThreadPoolExecutor searchExecutor(){
        int platforms=PLATFORMS.length;
        return new ThreadPoolExecutor(platforms,platforms,0,TimeUnit.MILLISECONDS,new ArrayBlockingQueue<>(platforms));
    }

    static String read(InputStream stream) throws IOException {
        if(stream==null)throw new IOException();
        try(InputStream input=stream; ByteArrayOutputStream out=new ByteArrayOutputStream()){
            byte[] bytes=new byte[16384];
            for(int n;(n=input.read(bytes))!=-1;){
                if(Thread.currentThread().isInterrupted() || out.size()+n>LIMIT)throw new IOException();
                out.write(bytes,0,n);
            }
            return out.toString("UTF-8");
        }
    }

    static JSONObject request(String link,JSONObject opts) throws Exception {
        if(!https(link))throw new IOException("HTTPS required");
        HttpsURLConnection c=(HttpsURLConnection)new URL(link).openConnection();
        try {
            int timeout=Math.min(10000,Math.max(1000,opts.optInt("timeout",9000)));
            c.setConnectTimeout(timeout);c.setReadTimeout(timeout);c.setUseCaches(false);
            String method=opts.optString("method","GET").toUpperCase(Locale.ROOT);
            if(!Arrays.asList("GET","POST","HEAD").contains(method))throw new IOException();
            c.setRequestMethod(method);
            JSONObject headers=opts.optJSONObject("headers");
            if(headers!=null)for(Iterator<String> it=headers.keys();it.hasNext();){
                String key=it.next(), value=headers.optString(key);
                if(key.matches("(?i)user-agent|accept|range|referer|content-type|origin")&&value.length()<4096)
                    c.setRequestProperty(key,value);
            }
            if(method.equals("POST")){
                c.setDoOutput(true);
                try(OutputStream body=c.getOutputStream()){body.write(opts.optString("body","").getBytes(StandardCharsets.UTF_8));}
            }
            int status=c.getResponseCode();
            JSONObject fields=new JSONObject();
            for(Map.Entry<String,List<String>> entry:c.getHeaderFields().entrySet()){
                String key=entry.getKey();
                if(key!=null&&!entry.getValue().isEmpty())fields.put(key.toLowerCase(Locale.ROOT),entry.getValue().get(0));
            }
            String body=status>=400?"":read(c.getInputStream());
            return new JSONObject().put("statusCode",status).put("headers",fields).put("body",body);
        }finally{c.disconnect();}
    }

    static String download(String link) throws Exception {
        JSONObject response=request(link,new JSONObject());
        if(response.getInt("statusCode")!=200)throw new IOException();
        return response.getString("body");
    }

    static List<MusicLibrary.Song> search(String platform,String query) throws Exception {
        String term=URLEncoder.encode(query,"UTF-8");
        String url=switch(platform){
            case "wy" -> "https://music.163.com/api/cloudsearch/pc?type=1&offset=0&limit=12&s="+term;
            case "tx" -> "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?format=json&p=1&n=12&w="+term;
            case "kw" -> "https://search.kuwo.cn/r.s?client=kt&pn=0&rn=12&ft=music&itemset=web_2013&rformat=json&encoding=utf8&all="+term;
            default -> "https://songsearch.kugou.com/song_search_v2?page=1&pagesize=12&keyword="+term;
        };
        return parse(platform,new JSONObject(download(url)));
    }

    static List<MusicLibrary.Song> parse(String platform,JSONObject root) throws JSONException {
        JSONArray rows=switch(platform){
            case "wy" -> root.getJSONObject("result").getJSONArray("songs");
            case "tx" -> root.getJSONObject("data").getJSONObject("song").getJSONArray("list");
            case "kw" -> root.getJSONArray("abslist");
            default -> root.getJSONObject("data").getJSONArray("lists");
        };
        List<MusicLibrary.Song> songs=new ArrayList<>();
        Set<String> seen=new HashSet<>();
        for(int i=0;i<rows.length();i++){
            JSONObject s=rows.optJSONObject(i);
            if(s==null)continue;
            String id,title,artist,album;long ms;
            switch(platform){
                case "wy":
                    id=s.optString("id");title=s.optString("name");artist=artists(s.optJSONArray("ar"));
                    JSONObject record=s.optJSONObject("al");album=record==null?"":record.optString("name");
                    ms=s.optLong("dt");break;
                case "tx":
                    id=s.optString("songmid");title=s.optString("songname");artist=artists(s.optJSONArray("singer"));
                    album=s.optString("albumname");ms=s.optLong("interval")*1000;break;
                case "kw":
                    id=s.optString("MUSICRID").replace("MUSIC_","");title=s.optString("NAME",s.optString("SONGNAME"));
                    artist=s.optString("ARTIST");album=s.optString("ALBUM");ms=s.optLong("DURATION")*1000;break;
                default:
                    id=s.optString("FileHash",s.optString("Hash"));title=s.optString("SongName");
                    artist=s.optString("SingerName");album=s.optString("AlbumName");ms=s.optLong("Duration")*1000;
            }
            id=id.trim();title=clean(title,"");
            if(id.isEmpty()||id.equals("null")||title.isEmpty()||!seen.add(id))continue;
            songs.add(new MusicLibrary.Song(platform+":"+id,"",title,clean(artist,"未知歌手"),
                    clean(album,"未知专辑"),Math.max(0,ms),0));
        }
        return songs;
    }

    private static String clean(String raw,String fallback){
        String text=raw.replace("\\u0026","&").replace("\\&","&").replace("<em>","").replace("</em>","")
                .replace("&nbsp;"," ").replace("&apos;","'").replace("&quot;","\"")
                .replace("&lt;","<").replace("&gt;",">");
        Matcher matcher=ENTITY.matcher(text);
        StringBuffer out=new StringBuffer();
        while(matcher.find()){
            String digits=matcher.group(1);
            try {
                int code=digits.startsWith("x")?Integer.parseInt(digits.substring(1),16):Integer.parseInt(digits);
                if(code<0xd800||code>0xdfff)matcher.appendReplacement(out,Matcher.quoteReplacement(new String(Character.toChars(code))));
            }catch(IllegalArgumentException ignored){}
        }
        String value=matcher.appendTail(out).toString().replace("&amp;","&").trim();
        return value.isEmpty()||value.equals("null")?fallback:value;
    }

    private static String artists(JSONArray list){
        StringJoiner names=new StringJoiner(", ");
        if(list!=null)for(int i=0;i<list.length();i++){
            JSONObject artist=list.optJSONObject(i);
            if(artist!=null)names.add(artist.optString("name"));
        }
        return names.toString();
    }
}

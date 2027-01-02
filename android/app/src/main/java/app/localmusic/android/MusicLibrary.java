package app.localmusic.android;

import android.content.ContentResolver;
import android.content.Context;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.provider.DocumentsContract;
import android.provider.OpenableColumns;
import android.util.AtomicFile;

import org.json.JSONArray;
import org.json.JSONObject;
import java.io.*;
import java.security.MessageDigest;
import java.util.*;

final class MusicLibrary {
    static final Set<String> EXTENSIONS = Collections.unmodifiableSet(new HashSet<>(Arrays.asList("mp3","m4a","m4b","aac","flac","wav","ogg","oga","opus",
            "mp2","wave","amr","3gp","mp4","webm")));
    static final class Song {
        final String id, file, title, artist, album;
        final long length;
        final int trackNumber;
        Song(String id, String file, String title, String artist, String album, long length, int trackNumber) {
            this.id=id; this.file=file; this.title=title; this.artist=artist; this.album=album;
            this.length=length; this.trackNumber=Math.max(0,trackNumber);
        }
        Song(JSONObject o) throws Exception {
            this(o.getString("id"),o.getString("file"),o.getString("title"),o.getString("artist"),
                    o.optString("album","未知专辑"),o.getLong("length"),o.optInt("trackNumber",0));
        }
        JSONObject json() throws Exception {
            return new JSONObject().put("id",id).put("file",file).put("title",title).put("artist",artist)
                    .put("album",album).put("length",length).put("trackNumber",trackNumber);
        }
        boolean online(){return id.contains(":");}
        String platform(){
            if(!online())return "";
            return switch(id.substring(0,id.indexOf(":"))){
                case "wy" -> "网易云";case "tx" -> "QQ音乐";case "kw" -> "酷我";default -> "酷狗";
            };
        }
        boolean matches(String text) {
            String all=(title+" "+artist+" "+album).toLowerCase(Locale.ROOT);
            for (String part : text.toLowerCase(Locale.ROOT).trim().split("\\s+"))
                if (!part.isEmpty() && !all.contains(part)) return false;
            return true;
        }
    }
    static final class Imported {
        int added, duplicates, failed;
        String summary() {
            return "导入 "+added+" 首"+(duplicates>0?" · 重复 "+duplicates+" 首":"")+
                    (failed>0?" · 无法读取 "+failed+" 项":"");
        }
    }

    private static MusicLibrary shared;
    static synchronized MusicLibrary get(Context context) {
        if (shared==null) shared=new MusicLibrary(context.getApplicationContext());
        return shared;
    }

    private final Context context;
    private final File audio, covers, staging;
    private final AtomicFile index;
    private final LinkedHashMap<String,Song> songs = new LinkedHashMap<>();
    private final HashSet<String> stars = new HashSet<>();
    private TrackSort sort = TrackSort.DEFAULT;
    private boolean healthy=true;

    private MusicLibrary(Context context) {
        this.context=context;
        File root=new File(context.getFilesDir(),"vsound");
        audio=new File(root,"audio");
        covers=new File(root,"covers");
        staging=new File(context.getCacheDir(),"vsound-import");
        index=new AtomicFile(new File(root,"library.json"));
        try {
            if (index.getBaseFile().exists()) {
                JSONObject rootJson=new JSONObject(new String(index.readFully(), java.nio.charset.StandardCharsets.UTF_8));
                JSONArray entries=rootJson.getJSONArray("songs");
                for(int i=0;i<entries.length();i++) {
                    Song song=new Song(entries.getJSONObject(i));
                    if (valid(song) && file(song).isFile()) songs.put(song.id,song);
                }
                JSONArray favorites=rootJson.optJSONArray("favorites");
                if(favorites!=null) for(int i=0;i<favorites.length();i++) {
                    String id=favorites.optString(i);
                    if(songs.containsKey(id)) stars.add(id);
                }
                TrackSort.Field field=TrackSort.Field.fromKey(rootJson.optString("sortField",TrackSort.Field.TITLE.key));
                sort=new TrackSort(field,rootJson.optBoolean("sortAscending",true));
            }
        } catch(Exception e) {
            healthy=false; songs.clear(); stars.clear(); sort=TrackSort.DEFAULT;
        }
    }
    synchronized boolean healthy() { return healthy; }
    synchronized Song find(String id) { return songs.get(id); }
    synchronized ArrayList<Song> list() { return sort.sorted(new ArrayList<>(songs.values())); }
    synchronized TrackSort sort() { return sort; }
    synchronized void setSort(TrackSort next) throws IOException {
        if (!healthy||next==null||next.equals(sort)) return;
        TrackSort old=sort;
        sort=next;
        try { saveIndex(); } catch(IOException e) { sort=old; throw e; }
    }
    synchronized boolean isFavorite(String id) { return stars.contains(id); }
    synchronized void favorite(String id) throws IOException {
        if (!healthy||!songs.containsKey(id)) return;
        boolean old=stars.contains(id);
        if(old)stars.remove(id);else stars.add(id);
        try { saveIndex(); } catch(IOException e) { if(old)stars.add(id);else stars.remove(id);throw e; }
    }
    File file(Song s) { return new File(audio,s.file); }
    File cover(Song s) { return new File(covers,s.id+".jpg"); }

    Imported importFiles(List<Uri> picks, boolean tree) {
        Imported result=new Imported();
        if(!healthy()) { result.failed=picks.size(); return result; }
        ArrayList<Uri> files=new ArrayList<>();
        for (Uri pick:picks) {
            if (!ContentResolver.SCHEME_CONTENT.equals(pick.getScheme())) {result.failed++;continue;}
            try { if (tree) walk(pick,files); else files.add(pick); }
            catch(Exception e) { result.failed++; }
        }
        if(files.isEmpty()&&result.failed==0)result.failed++;
        for(Uri uri:files) {
            try { if(copyOne(uri))result.added++; else result.duplicates++; }
            catch(Exception e) { result.failed++; }
        }
        return result;
    }

    private void walk(Uri tree, ArrayList<Uri> files) throws IOException {
        ContentResolver cr=context.getContentResolver();
        ArrayDeque<String> pending=new ArrayDeque<>();
        HashSet<String> visited=new HashSet<>();
        pending.add(DocumentsContract.getTreeDocumentId(tree));
        String[] columns={DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_MIME_TYPE,DocumentsContract.Document.COLUMN_DISPLAY_NAME};
        while(!pending.isEmpty()) {
            String parent=pending.removeFirst();
            if(!visited.add(parent))continue;
            Uri query=DocumentsContract.buildChildDocumentsUriUsingTree(tree,parent);
            try(Cursor cursor=cr.query(query,columns,null,null,null)) {
                if(cursor==null)throw new IOException("Unavailable folder");
                while(cursor.moveToNext()) {
                    String id=cursor.getString(0),mime=cursor.getString(1),name=cursor.getString(2);
                    if(id==null)continue;
                    if(DocumentsContract.Document.MIME_TYPE_DIR.equals(mime)) pending.addLast(id);
                    else if(ext(name==null?"":name,mime)!=null)
                        files.add(DocumentsContract.buildDocumentUriUsingTree(tree,id));
                }
            }
        }
    }

    /** Never retain third-party provider access: copy the explicit selection into private app data. */
    private boolean copyOne(Uri uri) throws Exception {
        ContentResolver resolver=context.getContentResolver();
        String filename=null;
        try(Cursor name=resolver.query(uri,new String[]{OpenableColumns.DISPLAY_NAME},null,null,null)) {
            if(name!=null&&name.moveToFirst())filename=name.getString(0);
        }
        String suffix=ext(filename==null?"":filename,resolver.getType(uri));
        if(suffix==null)throw new IOException("Unsupported audio");
        if(filename==null) filename="未命名音频."+suffix;
        ensure(staging);
        final File temp=File.createTempFile("import-","."+suffix,staging);
        File installed=null;
        boolean committed=false;
        try {
            MessageDigest sha=MessageDigest.getInstance("SHA-256");
            try(InputStream in=resolver.openInputStream(uri);FileOutputStream out=new FileOutputStream(temp)) {
                if(in==null)throw new IOException("No file");
                byte[] block=new byte[128*1024];
                int n;long length=0;
                while((n=in.read(block))!=-1) {
                    if(n==0)continue;
                    out.write(block,0,n);sha.update(block,0,n);length+=n;
                }
                if(length<16)throw new IOException("Empty audio");
                out.getFD().sync();
            }
            String id=hex(sha.digest());
            synchronized(this) { if(songs.containsKey(id))return false; }
            String title=null,artist=null,album=null;
            long duration;
            int trackNumber=0;
            byte[] image=null;
            MediaMetadataRetriever r=new MediaMetadataRetriever();
            try {
                r.setDataSource(temp.getPath());
                duration=Long.parseLong(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION));
                if(duration<=0)throw new IOException("Cannot decode audio");
                title=r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE);
                artist=r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST);
                album=r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM);
                trackNumber=parseTrackNumber(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_CD_TRACK_NUMBER));
                try { image=r.getEmbeddedPicture(); } catch(RuntimeException ignored) {}
            } finally { try {r.release();}catch(Exception ignored){} }
            int dot=filename.lastIndexOf('.');
            String fallback=dot>0?filename.substring(0,dot):filename;
            String[] split=fallback.split(" - ",2);
            Song song=new Song(id,id+"."+suffix,nonempty(title,split.length==2?split[1]:fallback),
                    nonempty(artist,split.length==2?split[0]:"未知歌手"),nonempty(album,"未知专辑"),duration,trackNumber);

            synchronized(this) {
                if(songs.containsKey(id))return false;
                ensure(audio);
                File dest=file(song);
                if(!dest.exists()) {
                    if(!temp.renameTo(dest))throw new IOException("Cannot store copy");
                    installed=dest;
                }
                if(image!=null) try { thumbnail(image,cover(song)); } catch(IOException ignored) {}
                songs.put(id,song);
                try { saveIndex(); }
                catch(IOException e) { songs.remove(id);throw e; }
                committed=true;
            }
            return true;
        } finally {
            if(!committed&&installed!=null)installed.delete();
            temp.delete();
        }
    }

    private void saveIndex() throws IOException {
        FileOutputStream out=null;
        try {
            ensure(index.getBaseFile().getParentFile());
            JSONArray entries=new JSONArray();
            for(Song s:songs.values())entries.put(s.json());
            JSONObject obj=new JSONObject().put("songs",entries).put("favorites",new JSONArray(stars))
                    .put("sortField",sort.field.key).put("sortAscending",sort.ascending);
            out=index.startWrite();
            out.write(obj.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
            index.finishWrite(out);
        } catch(Exception e) {
            if(out!=null)index.failWrite(out);
            throw new IOException("Cannot save music library",e);
        }
    }
    private void thumbnail(byte[] bytes,File dest) throws IOException {
        if(bytes.length>8_000_000 || dest.exists())return;
        BitmapFactory.Options opts=new BitmapFactory.Options();opts.inJustDecodeBounds=true;
        BitmapFactory.decodeByteArray(bytes,0,bytes.length,opts);
        if(opts.outWidth<1||opts.outHeight<1)return;
        opts.inSampleSize=1;while(Math.max(opts.outWidth,opts.outHeight)/opts.inSampleSize>460)opts.inSampleSize*=2;
        opts.inJustDecodeBounds=false;
        Bitmap art=BitmapFactory.decodeByteArray(bytes,0,bytes.length,opts);
        if(art==null)return;
        try {
            ensure(covers);
            try(FileOutputStream out=new FileOutputStream(dest)) {
                if(!art.compress(Bitmap.CompressFormat.JPEG,87,out))throw new IOException("Cover failed");
            }
        } finally { art.recycle(); }
    }

    private static void ensure(File dir) throws IOException {
        if(!dir.isDirectory()&&!dir.mkdirs()&&!dir.isDirectory())throw new IOException("Cannot create storage");
    }
    private static int parseTrackNumber(String value) {
        if(value==null)return 0;
        int slash=value.indexOf('/');
        String number=(slash>=0?value.substring(0,slash):value).trim();
        try { return Math.max(0,Integer.parseInt(number)); }
        catch(NumberFormatException e) { return 0; }
    }
    private static boolean valid(Song s) { return s.id.matches("[a-f0-9]{64}")&&s.file.startsWith(s.id+".")&&!s.file.contains("/")&&s.length>0; }
    private static String nonempty(String s,String other) { return s==null||s.trim().isEmpty()?other:s.trim(); }
    private static String hex(byte[] bytes) {
        final char[] alphabet="0123456789abcdef".toCharArray(), out=new char[bytes.length*2];
        for(int i=0;i<bytes.length;i++){int v=bytes[i]&255;out[i*2]=alphabet[v>>>4];out[i*2+1]=alphabet[v&15];}
        return new String(out);
    }
    private static String ext(String name,String mime) {
        int i=name.lastIndexOf('.');
        String e=i<0?"":name.substring(i+1).toLowerCase(Locale.ROOT);
        if(EXTENSIONS.contains(e))return e;
        if(mime==null)return null;
        switch(mime.toLowerCase(Locale.ROOT)){
            case "audio/mpeg":return "mp3";
            case "audio/mp4":return "m4a";
            case "audio/wave":case "audio/wav":case "audio/x-wav":return "wav";
            case "audio/flac":case "audio/x-flac":return "flac";
            case "application/ogg":case "audio/ogg":return "ogg";
            case "audio/aac":return "aac";
            case "audio/opus":return "opus";
            default:return null;
        }
    }
}

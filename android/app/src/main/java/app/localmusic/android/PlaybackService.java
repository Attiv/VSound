package app.localmusic.android;

import android.app.*;
import android.content.*;
import android.content.pm.ServiceInfo;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.*;
import android.media.session.*;
import android.os.*;

import org.json.JSONObject;
import java.util.*;

/** Only a system media session is published; the local service binder and files are private. */
public final class PlaybackService extends Service {
    private static final String CHANNEL = "vsound_playback";
    private static final int NOTIFICATION = 372;
    private static final String PLAY="vsound.action.PLAY", PAUSE="vsound.action.PAUSE",
            NEXT="vsound.action.NEXT", PREV="vsound.action.PREV", STOP="vsound.action.STOP";
    final class LocalBinder extends Binder { PlaybackService service() { return PlaybackService.this; } }
    private final LocalBinder binder=new LocalBinder();
    private MusicLibrary library;
    private AudioManager audio;
    private AudioFocusRequest focus;
    private MediaSession session;
    private MediaPlayer media;
    private LXResolver resolver;
    private final Map<String,MusicLibrary.Song> streams=new HashMap<>();
    private PlayQueue queue;
    private boolean preparing,buffering,ready,wanted,started,notified,foreground,hasFocus,resumeOnGain;
    private long pendingPosition,revision;
    private String error;
    private Bitmap cover;
    private String artID;
    private final Handler main=new Handler(Looper.getMainLooper());
    private final Runnable streamTimeout=this::tryNextSource;
    private final Runnable saveProgress=new Runnable() {
        @Override public void run() {
            if(!wanted)return;
            pendingPosition=position();
            store(false,pendingPosition);
            main.postDelayed(this,2000);
        }
    };
    private final BroadcastReceiver unplug=new BroadcastReceiver() {
        @Override public void onReceive(Context c,Intent in) { if(AudioManager.ACTION_AUDIO_BECOMING_NOISY.equals(in.getAction())) pause(); }
    };

    @Override public void onCreate() {
        super.onCreate();
        library=MusicLibrary.get(this);
        audio=(AudioManager)getSystemService(AUDIO_SERVICE);
        focus=new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes())
                .setOnAudioFocusChangeListener(this::focusChanged,main)
                .setWillPauseWhenDucked(false)
                .build();
        session=new MediaSession(this,"VSound");
        session.setSessionActivity(mainIntent());
        session.setCallback(new MediaSession.Callback() {
            @Override public void onPlay(){play();}
            @Override public void onPause(){pause();}
            @Override public void onSkipToNext(){next(false);}
            @Override public void onSkipToPrevious(){previous();}
            @Override public void onSeekTo(long pos){seek(pos);}
            @Override public void onStop(){stopPlayback();}
        },main);
        getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel(CHANNEL,"正在播放",NotificationManager.IMPORTANCE_LOW));
        IntentFilter filter=new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY);
        if(Build.VERSION.SDK_INT>=33)registerReceiver(unplug,filter,Context.RECEIVER_NOT_EXPORTED);
        else registerReceiver(unplug,filter);
        JSONObject saved;
        try{saved=new JSONObject(getSharedPreferences("playback",MODE_PRIVATE).getString("state","{}"));}
        catch(Exception e){saved=new JSONObject();}
        queue=PlayQueue.read(saved);
        HashSet<String> valid=new HashSet<>();for(MusicLibrary.Song s:library.list())valid.add(s.id);
        queue.retain(valid);
        pendingPosition=clampPosition(saved.optLong("position",0));
        updateSession();
    }
    @Override public IBinder onBind(Intent intent) { return binder; }
    @Override public int onStartCommand(Intent intent,int flags,int startId) {
        started=true;
        String a=intent==null?null:intent.getAction();
        if(PLAY.equals(a))play();
        else if(PAUSE.equals(a))pause();
        else if(NEXT.equals(a))next(false);
        else if(PREV.equals(a))previous();
        else if(STOP.equals(a))stopPlayback();
        return START_NOT_STICKY;
    }

    private static AudioAttributes attributes() {
        return new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();
    }
    MusicLibrary.Song find(String id){return streams.containsKey(id)?streams.get(id):library.find(id);}
    MusicLibrary.Song current(){return find(queue.current);}
    long duration(){
        if(media!=null&&ready)try{int ms=media.getDuration();if(ms>0)return ms;}catch(RuntimeException ignored){}
        return current()==null?0:current().length;
    }

    void startOnline(MusicLibrary.Song song,List<MusicLibrary.Song> rows){
        if(streams.isEmpty())store(true);
        streams.clear();
        ArrayList<String> ids=new ArrayList<>();
        for(MusicLibrary.Song row:rows){streams.put(row.id,row);ids.add(row.id);}
        queue.start(song.id,ids);open(0,true);
    }
    List<String> upcoming(){return queue.upcoming();}
    boolean playing(){return wanted;}
    boolean loading(){return preparing||buffering;}
    boolean shuffled(){return queue.shuffled;}
    int repeat(){return queue.repeat;}
    long revision(){return revision;}
    String error(){return error;}
    long position(){
        if(ready&&media!=null)try{return media.getCurrentPosition();}catch(RuntimeException ignored){}
        return pendingPosition;
    }

    void start(String id,List<String> list) {
        if(library.find(id)==null)return;
        streams.clear();queue.start(id,list);open(0,true);
    }
    void jump(String id){
        if(Objects.equals(queue.current,id)){toggle();return;}
        if(find(id)==null||!queue.items.contains(id))return;
        queue.jump(id);open(0,true);
    }
    void toggle(){if(wanted)pause();else play();}
    void play() {
        if(wanted)return;
        error=null;
        if(current()==null) {
            ArrayList<MusicLibrary.Song> librarySongs=library.list();if(librarySongs.isEmpty())return;
            ArrayList<String> ids=new ArrayList<>();for(MusicLibrary.Song s:librarySongs)ids.add(s.id);
            start(ids.get(0),ids);return;
        }
        if(media==null){open(pendingPosition,true);return;}
        wanted=true;
        if(!promote())return;
        if(ready)actuallyPlay();
        updateSession();
    }
    void pause() { lowPause(true,true); }
    private void lowPause(boolean yieldFocus,boolean clearResume) {
        if(clearResume)resumeOnGain=false;
        if(ready&&media!=null) {
            try {media.pause();pendingPosition=media.getCurrentPosition();}catch(RuntimeException ignored){}
        }
        wanted=false;
        if(resolver!=null&&loading())releaseMedia();
        main.removeCallbacks(saveProgress);
        if(yieldFocus)abandon();
        if(foreground&&yieldFocus){stopForeground(STOP_FOREGROUND_DETACH);foreground=false;}
        store(true);updateSession();
    }
    void next(boolean automatic) {
        boolean start=wanted||automatic;
        String id=queue.next(automatic);
        if(id!=null)open(0,start);
        else if(automatic){lowPause(true,true);seek(0);}
    }
    void previous() {
        if(position()>3400){seek(0);return;}
        String id=queue.previous();if(id!=null)open(0,wanted);
    }
    void seek(long desired) {
        pendingPosition=clampPosition(desired);
        if(ready&&media!=null)try{media.seekTo(pendingPosition,MediaPlayer.SEEK_CLOSEST);}catch(RuntimeException ignored){}
        store(false,pendingPosition);updateSession(pendingPosition);
    }
    void addNext(String id){if(library.find(id)==null)return;queue.playNext(id);updateSession();store(false);}
    void removeNext(String id){queue.remove(id);updateSession();store(false);}
    void shuffle(){queue.toggleShuffle();updateSession();store(false);}
    void cycle(){queue.cycleRepeat();updateSession();store(false);}

    private void open(long pos,boolean start) {
        releaseMedia();pendingPosition=clampPosition(pos);wanted=start;error=null;
        MusicLibrary.Song song=current();
        if(song==null||(!song.online()&&!library.file(song).isFile())){fail("设备上的文件不可读取，请重新导入。");return;}
        if(start&&!promote())return;
        if(song.online()){
            if(!start){updateSession();return;}
            resolver=new LXResolver(this,song,url->{
                if(url==null)fail("音源不可用，请检查网络或更换音源。");
                else prepare(url,true);
            });
            if(!resolver.hasSources()){fail("请先在「在线音乐 → 音源」中启用一个音源。");return;}
            tryNextSource();
        }else prepare(library.file(song).getPath(),false);
    }
    private void tryNextSource(){
        if(!wanted||resolver==null)return;
        main.removeCallbacks(saveProgress);
        releasePlayer();
        preparing=true;
        updateSession();
        resolver.next();
    }
    private void prepare(String source,boolean online){
        try {
            MediaPlayer m=new MediaPlayer();media=m;preparing=true;
            m.setAudioAttributes(attributes());
            m.setWakeMode(getApplicationContext(),PowerManager.PARTIAL_WAKE_LOCK);
            m.setDataSource(source);
            m.setOnPreparedListener(p->{
                if(p!=media)return;
                main.removeCallbacks(streamTimeout);
                preparing=false;ready=true;
                if(pendingPosition>0)try{p.seekTo(pendingPosition,MediaPlayer.SEEK_CLOSEST);}catch(RuntimeException ignored){}
                if(wanted)actuallyPlay();else updateSession(pendingPosition);
            });
            m.setOnSeekCompleteListener(p->{if(p==media&&ready)updateSession();});
            m.setOnCompletionListener(p->{if(p==media&&wanted)next(true);});
            m.setOnErrorListener((p,a,b)->{
                if(p!=media)return true;
                if(!online)fail("系统无法解码这首歌。请尝试 MP3、FLAC、AAC 或 WAV。");
                else if(wanted)tryNextSource();
                else releaseMedia();
                return true;
            });
            if(online){
                main.postDelayed(streamTimeout,20000);
                m.setOnInfoListener((p,what,extra)->{
                    if(p!=media||!wanted||!ready)return false;
                    if(what!=MediaPlayer.MEDIA_INFO_BUFFERING_START&&what!=MediaPlayer.MEDIA_INFO_BUFFERING_END)return false;
                    buffering=what==MediaPlayer.MEDIA_INFO_BUFFERING_START;
                    main.removeCallbacks(streamTimeout);
                    if(buffering)main.postDelayed(streamTimeout,20000);
                    updateSession();
                    return true;
                });
            }
            m.prepareAsync();
            store(false);updateSession();
        } catch(Exception e){
            if(online)tryNextSource();else fail("设备上的音频不可读取。");
        }
    }
    private void actuallyPlay() {
        if(!ready||media==null||!wanted)return;
        try {
            if(!hasFocus){
                hasFocus=audio.requestAudioFocus(focus)==AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
                if(!hasFocus){fail("音频被系统或其他应用占用，请稍后重试。");return;}
            }
            if(duration()>0&&position()>=duration()-70){pendingPosition=0;media.seekTo(0,MediaPlayer.SEEK_CLOSEST);}
            media.setVolume(1,1);media.start();
            main.removeCallbacks(saveProgress);main.postDelayed(saveProgress,2000);updateSession();
        }catch(RuntimeException e){fail("无法开启播放，请稍后重试。");}
    }
    private void focusChanged(int mode) {
        if(mode==AudioManager.AUDIOFOCUS_GAIN){
            if(media!=null&&ready)try{media.setVolume(1,1);}catch(RuntimeException ignored){}
            if(resumeOnGain){resumeOnGain=false;play();}
        }else if(mode==AudioManager.AUDIOFOCUS_LOSS){
            lowPause(true,true);
        }else if(mode==AudioManager.AUDIOFOCUS_LOSS_TRANSIENT){
            resumeOnGain=wanted;lowPause(false,false);
        }else if(mode==AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK&&media!=null&&ready){
            try{media.setVolume(.22f,.22f);}catch(RuntimeException ignored){}
        }
    }
    private void abandon(){if(hasFocus){audio.abandonAudioFocusRequest(focus);hasFocus=false;}}
    private void fail(String text){
        error=text;wanted=false;releaseMedia();main.removeCallbacks(saveProgress);abandon();
        if(foreground){stopForeground(STOP_FOREGROUND_DETACH);foreground=false;}updateSession();
    }
    private void stopPlayback(){
        lowPause(true,true);releaseMedia();
        getSystemService(NotificationManager.class).cancel(NOTIFICATION);notified=false;started=false;
        session.setActive(false);stopSelf();
    }
    private void releaseMedia(){
        if(resolver!=null){resolver.cancel();resolver=null;}
        releasePlayer();
    }
    private void releasePlayer(){
        main.removeCallbacks(streamTimeout);
        MediaPlayer old=media;media=null;ready=false;preparing=false;buffering=false;
        if(old!=null)try{old.release();}catch(RuntimeException ignored){}
    }

    private boolean promote(){
        if(foreground)return true;
        try {
            if(!started){startService(new Intent(this,PlaybackService.class));started=true;}
            Notification n=notification();
            if(Build.VERSION.SDK_INT>=29)startForeground(NOTIFICATION,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
            else startForeground(NOTIFICATION,n);
            notified=true;foreground=true;return true;
        }catch(RuntimeException e){
            error="系统未允许后台播放，请回到维音后再点播放。";wanted=false;updateSession();return false;
        }
    }
    private long clampPosition(long value){return Math.min(Math.max(0,value),duration());}
    private void store(boolean sync){store(sync,position());}
    private void store(boolean sync,long pos){
        if(!streams.isEmpty())return; // The saved queue only references offline copies.
        try{
            SharedPreferences.Editor edit=getSharedPreferences("playback",MODE_PRIVATE).edit()
                    .putString("state",queue.json(pos).toString());
            if(sync)edit.commit();else edit.apply();
        }catch(Exception ignored){}
    }

    private void updateSession(){updateSession(position());}
    // Android 13+ exempts MediaStyle notifications associated with an active MediaSession.
    @android.annotation.SuppressLint("NotificationPermission")
    private void updateSession(long pos){
        MusicLibrary.Song song=current();revision++;
        if(song!=null){
            if(!song.id.equals(artID)){
                artID=song.id;
                cover=song.online()?null:BitmapFactory.decodeFile(library.cover(song).getPath());
            }
            MediaMetadata.Builder builder=new MediaMetadata.Builder()
                 .putString(MediaMetadata.METADATA_KEY_TITLE,song.title)
                 .putString(MediaMetadata.METADATA_KEY_ARTIST,song.artist)
                 .putString(MediaMetadata.METADATA_KEY_ALBUM,song.album)
                 .putLong(MediaMetadata.METADATA_KEY_DURATION,duration())
                 .putString(MediaMetadata.METADATA_KEY_MEDIA_ID,song.id);
            if(cover!=null)builder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART,cover);
            session.setMetadata(builder.build());
        }else session.setMetadata(null);
        final int playback=error!=null?PlaybackState.STATE_ERROR:
                song==null?PlaybackState.STATE_NONE:loading()?PlaybackState.STATE_BUFFERING:
                wanted?PlaybackState.STATE_PLAYING:PlaybackState.STATE_PAUSED;
        PlaybackState.Builder progress=new PlaybackState.Builder()
                 .setActions(PlaybackState.ACTION_PLAY|PlaybackState.ACTION_PAUSE|PlaybackState.ACTION_PLAY_PAUSE|
                             PlaybackState.ACTION_SKIP_TO_NEXT|PlaybackState.ACTION_SKIP_TO_PREVIOUS|
                             PlaybackState.ACTION_SEEK_TO|PlaybackState.ACTION_STOP)
                 .setState(playback,pos,playback==PlaybackState.STATE_PLAYING?1f:0f,SystemClock.elapsedRealtime());
        if(error!=null)progress.setErrorMessage(error);
        session.setPlaybackState(progress.build());session.setActive(song!=null);
        if(notified) getSystemService(NotificationManager.class).notify(NOTIFICATION,notification());
    }
    private PendingIntent mainIntent(){
        Intent i=new Intent(this,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
        return PendingIntent.getActivity(this,1,i,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
    }
    private PendingIntent action(String action,int code){
        Intent i=new Intent(this,PlaybackService.class).setAction(action);
        return PLAY.equals(action)?PendingIntent.getForegroundService(this,code,i,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT)
                                 :PendingIntent.getService(this,code,i,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
    }
    private Notification notification(){
        MusicLibrary.Song s=current();
        Notification.Builder n=new Notification.Builder(this,CHANNEL).setSmallIcon(android.R.drawable.ic_media_play)
                .setContentTitle(s==null?"维音":s.title).setContentText(s==null?"本机音乐":s.artist)
                .setContentIntent(mainIntent()).setDeleteIntent(action(STOP,12))
                .setCategory(Notification.CATEGORY_TRANSPORT).setOnlyAlertOnce(true)
                .setVisibility(Notification.VISIBILITY_PUBLIC).setOngoing(wanted)
                .addAction(new Notification.Action.Builder(android.R.drawable.ic_media_previous,"上一首",action(PREV,3)).build())
                .addAction(new Notification.Action.Builder(wanted?android.R.drawable.ic_media_pause:android.R.drawable.ic_media_play,
                                                            wanted?"暂停":"播放",wanted?action(PAUSE,4):action(PLAY,5)).build())
                .addAction(new Notification.Action.Builder(android.R.drawable.ic_media_next,"下一首",action(NEXT,6)).build())
                .setStyle(new Notification.MediaStyle().setMediaSession(session.getSessionToken()).setShowActionsInCompactView(0,1,2));
        if(cover!=null)n.setLargeIcon(cover);
        return n.build();
    }
    @Override public void onTaskRemoved(Intent root) {if(!wanted)stopPlayback();}
    @Override public void onDestroy(){
        main.removeCallbacks(saveProgress);store(false);
        if(foreground)stopForeground(STOP_FOREGROUND_REMOVE);
        else getSystemService(NotificationManager.class).cancel(NOTIFICATION);
        releaseMedia();abandon();unregisterReceiver(unplug);session.release();
        super.onDestroy();
    }
}

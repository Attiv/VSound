package app.localmusic.android;

import android.app.*;
import android.content.*;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.*;
import android.text.*;
import android.view.*;
import android.view.inputmethod.InputMethodManager;
import android.widget.*;

import org.json.*;
import java.io.IOException;
import java.util.*;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ThreadPoolExecutor;

public final class MainActivity extends Activity {
    private static final int FILES=21, FOLDER=22, SCRIPT=23;
    private MusicLibrary library;
    private PlaybackService playback;
    private boolean bound, queuePage, favoriteOnly, importing, seekHeld;
    private long revision=-1;
    private final Handler main=new Handler(Looper.getMainLooper());
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private final android.util.LruCache<String,Bitmap> art=new android.util.LruCache<String,Bitmap>(4_000_000){
        @Override protected int sizeOf(String key,Bitmap bitmap){return bitmap.getAllocationByteCount();}
    };
    private int paper,raised,ink,sub,accent,line;
    private LinearLayout body,libraryTop,mini;
    private TextView libraryCount,statusLine,miniTitle,miniArtist,nowTitle,nowArtist,nowTime,nowShuffle,nowRepeat,nowFavorite;
    private TextView empty,detail;
    private Button importEmpty;
    private EditText search;
    private Button tabLibrary,tabQueue,tabStars,sortButton,miniPlay,miniNext,nowPlay;
    private ImageView miniCover,nowCover;
    private SeekBar nowSeek;
    private Dialog dialog;
    private ListView list;
    private SongAdapter adapter;
    private String status="";
    private boolean onlinePage;
    private Button tabOnline;
    private LinearLayout onlineTop;
    private EditText onlineQuery;
    private final ArrayList<MusicLibrary.Song> results=new ArrayList<>();
    private final ThreadPoolExecutor searches=OnlineMusic.searchExecutor();
    private volatile int generation;
    private int pending;
    private String submitted="";
    private final Runnable update=new Runnable(){
        @Override public void run(){updatePlayback();main.postDelayed(this,280);}
    };
    private final ServiceConnection connection=new ServiceConnection(){
        @Override public void onServiceConnected(ComponentName name,IBinder binder){
            playback=((PlaybackService.LocalBinder)binder).service();revision=-1;refreshRows();updatePlayback();
        }
        @Override public void onServiceDisconnected(ComponentName name){
            playback=null;revision=-1;refreshRows();updatePlayback();
        }
    };

    @Override public void onCreate(Bundle saved){
        super.onCreate(saved);
        library=MusicLibrary.get(this);
        boolean night=(getResources().getConfiguration().uiMode&Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES;
        paper=Color.parseColor(night?"#111921":"#F3F7F7");raised=Color.parseColor(night?"#1A2A33":"#FFFFFF");
        ink=Color.parseColor(night?"#ECF4F3":"#172731");sub=Color.parseColor(night?"#AEC2C1":"#45606B");
        accent=Color.parseColor(night?"#80D3C9":"#087B73");line=Color.parseColor(night?"#3A5360":"#CAD9D9");
        if(saved!=null){onlinePage=saved.getBoolean("online");queuePage=saved.getBoolean("queue");favoriteOnly=saved.getBoolean("favorites");}
        build();
        if(saved!=null){
            search.setText(saved.getString("search",""));
            onlineQuery.setText(saved.getString("query",""));
            if(saved.getBoolean("submitted"))searchOnline();
        }
        if(!library.healthy())status="本机曲库索引暂时无法读取；原文件未改动。";
        refreshRows();
    }
    @Override protected void onStart(){
        super.onStart();
        bound=bindService(new Intent(this,PlaybackService.class),connection,BIND_AUTO_CREATE);
        main.post(update);
    }
    @Override protected void onStop(){
        main.removeCallbacks(update);
        if(bound){unbindService(connection);bound=false;}
        playback=null;revision=-1;
        super.onStop();
    }
    @Override protected void onDestroy(){generation++;searches.shutdownNow();worker.shutdown();if(dialog!=null)dialog.dismiss();super.onDestroy();}
    @Override protected void onSaveInstanceState(Bundle b){
        b.putBoolean("online",onlinePage);b.putString("query",onlineQuery.getText().toString());
        b.putBoolean("submitted",!submitted.isEmpty());
        b.putBoolean("queue",queuePage);b.putBoolean("favorites",favoriteOnly);b.putString("search",search.getText().toString());
        super.onSaveInstanceState(b);
    }

    private void build(){
        body=vertical();body.setBackgroundColor(paper);
        body.setPadding(dp(14),dp(8),dp(14),dp(4));
        if(Build.VERSION.SDK_INT>=30){
            getWindow().setDecorFitsSystemWindows(false);
            body.setOnApplyWindowInsetsListener((v,in)->{
                android.graphics.Insets sys=in.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());
                android.graphics.Insets ime=in.getInsets(WindowInsets.Type.ime());
                v.setPadding(sys.left+dp(14),sys.top+dp(7),sys.right+dp(14),Math.max(sys.bottom,ime.bottom)+dp(3));
                return in;
            });
        }
        setContentView(body);

        LinearLayout top=horizontal();top.setGravity(Gravity.CENTER_VERTICAL);
        TextView brand=label("维音",28,ink,true);top.addView(brand,new LinearLayout.LayoutParams(0,dp(48),1));
        Button add=button("导入",()->choose(false));top.addView(add,wrap(70,48));
        Button folder=button("文件夹",()->choose(true));top.addView(folder,wrap(76,48));body.addView(top);

        LinearLayout tabs=horizontal();tabs.setPadding(0,0,0,dp(8));
        tabLibrary=button("曲库",()->{onlinePage=false;queuePage=false;hideKeyboard();refreshRows();});
        tabOnline=button("在线音乐",()->{onlinePage=true;queuePage=false;hideKeyboard();refreshRows();});
        tabQueue=button("播放队列",()->{onlinePage=false;queuePage=true;hideKeyboard();refreshRows();});
        tabs.addView(tabLibrary,new LinearLayout.LayoutParams(0,dp(48),1));
        tabs.addView(tabOnline,new LinearLayout.LayoutParams(0,dp(48),1));
        tabs.addView(tabQueue,new LinearLayout.LayoutParams(0,dp(48),1));body.addView(tabs);

        libraryTop=vertical();
        LinearLayout hero=vertical();hero.setPadding(dp(16),dp(13),dp(16),dp(13));
        GradientDrawable gradient=new GradientDrawable(GradientDrawable.Orientation.TL_BR,new int[]{0xFF195B58,0xFF223755});
        gradient.setCornerRadius(dp(18));hero.setBackground(gradient);
        hero.addView(label("离线曲库",13,0xFFD3F5EB,true));
        libraryCount=label("0 首歌曲",22,Color.WHITE,true);hero.addView(libraryCount);
        TextView note=label("你的音乐留在这台设备。",12,0xFFDAEBEF,false);hero.addView(note);
        libraryTop.addView(hero);
        LinearLayout find=horizontal();find.setGravity(Gravity.CENTER_VERTICAL);find.setPadding(0,dp(6),0,0);
        search=new EditText(this);search.setSingleLine(true);search.setTextSize(15);search.setTextColor(ink);search.setHintTextColor(sub);
        search.setHint("搜索歌名、歌手或专辑");search.setContentDescription("搜索曲库");
        search.setPadding(dp(12),0,dp(8),0);search.setBackground(shape(raised,11,line));search.setImeOptions(EditorInfoCompat.DONE);
        search.addTextChangedListener(new TextWatcher(){
            @Override public void beforeTextChanged(CharSequence s,int st,int c,int a){}
            @Override public void onTextChanged(CharSequence s,int st,int b,int c){refreshRows();}
            @Override public void afterTextChanged(Editable e){}
        });
        find.addView(search,new LinearLayout.LayoutParams(0,dp(48),1));
        tabStars=button("收藏",()->{favoriteOnly=!favoriteOnly;refreshRows();});find.addView(tabStars,wrap(74,48));
        sortButton=button("",()->showSortMenu(sortButton));find.addView(sortButton,wrap(96,48));libraryTop.addView(find);
        body.addView(libraryTop);
        onlineTop=horizontal();
        onlineQuery=new EditText(this);
        onlineQuery.setSingleLine();onlineQuery.setTextColor(ink);onlineQuery.setHintTextColor(sub);
        onlineQuery.setTextSize(15);onlineQuery.setHint("搜索歌名或歌手");onlineQuery.setContentDescription("在线搜索");
        onlineQuery.setBackground(shape(raised,11,line));onlineQuery.setPadding(dp(12),0,dp(8),0);
        onlineQuery.setImeOptions(android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH);
        onlineQuery.setOnEditorActionListener((v,action,event)->{searchOnline();return true;});
        onlineQuery.addTextChangedListener(new TextWatcher(){
            public void beforeTextChanged(CharSequence text,int st,int c,int a){}
            public void afterTextChanged(Editable text){}
            public void onTextChanged(CharSequence text,int st,int b,int c){
                if(!submitted.isEmpty()&&!submitted.equals(text.toString().trim())){
                    generation++;searches.getQueue().clear();pending=0;submitted="";results.clear();refreshRows();
                }
            }
        });
        onlineTop.addView(onlineQuery,new LinearLayout.LayoutParams(0,dp(48),1));
        onlineTop.addView(button("搜索",this::searchOnline),wrap(62,48));
        onlineTop.addView(button("音源",this::showSources),wrap(62,48));body.addView(onlineTop);

        statusLine=label("",12,sub,false);statusLine.setPadding(dp(4),dp(4),dp(4),dp(4));body.addView(statusLine);
        FrameLayout listBox=new FrameLayout(this);
        list=new ListView(this);list.setDivider(null);list.setDividerHeight(dp(2));list.setClipToPadding(false);
        list.setPadding(0,dp(4),0,dp(3));adapter=new SongAdapter();list.setAdapter(adapter);listBox.addView(list);
        LinearLayout placeholder=vertical();placeholder.setGravity(Gravity.TOP|Gravity.START);placeholder.setPadding(dp(16),dp(21),dp(16),dp(12));
        empty=label("",17,ink,true);placeholder.addView(empty);
        detail=label("",14,sub,false);detail.setPadding(0,dp(8),0,dp(7));placeholder.addView(detail);
        importEmpty=button("选择音乐文件",()->choose(false));placeholder.addView(importEmpty,wrap(170,48));listBox.addView(placeholder);
        list.setEmptyView(placeholder);body.addView(listBox,new LinearLayout.LayoutParams(-1,0,1));

        mini=horizontal();mini.setGravity(Gravity.CENTER_VERTICAL);mini.setPadding(dp(8),dp(5),dp(5),dp(5));
        mini.setBackground(shape(raised,13,line));miniCover=cover(42);mini.addView(miniCover,wrap(42,42));
        LinearLayout labels=vertical();labels.setPadding(dp(9),0,dp(1),0);
        miniTitle=label("",15,ink,true);miniTitle.setMaxLines(1);miniTitle.setEllipsize(TextUtils.TruncateAt.END);labels.addView(miniTitle);
        miniArtist=label("",12,sub,false);miniArtist.setMaxLines(1);miniArtist.setEllipsize(TextUtils.TruncateAt.END);labels.addView(miniArtist);
        labels.setOnClickListener(v->showNow());labels.setFocusable(true);labels.setContentDescription("打开正在播放");
        miniCover.setOnClickListener(v->showNow());
        mini.addView(labels,new LinearLayout.LayoutParams(0,dp(48),1));
        miniPlay=button("播放",()->{if(playback!=null)playback.toggle();});mini.addView(miniPlay,wrap(69,48));
        miniNext=button("下一首",()->{if(playback!=null)playback.next(false);});mini.addView(miniNext,wrap(69,48));body.addView(mini);
        mini.setVisibility(View.GONE);
    }

    private void searchOnline(){
        String term=onlineQuery.getText().toString().trim();
        if(term.isEmpty()){toast("请输入歌名或歌手");return;}
        hideKeyboard();
        if(pending>0&&term.equals(submitted))return;
        int token=++generation;
        searches.getQueue().clear();
        submitted=term;results.clear();pending=OnlineMusic.PLATFORMS.length;refreshRows();
        for(String platform:OnlineMusic.PLATFORMS)searches.execute(()->{
            if(token!=generation)return;
            ArrayList<MusicLibrary.Song> found=new ArrayList<>();
            try{found.addAll(OnlineMusic.search(platform,term));}catch(Exception ignored){}
            main.post(()->{
                if(token!=generation||isDestroyed())return;
                results.addAll(found);pending--;refreshRows();
            });
        });
    }

    private void showSources(){
        JSONArray sources=OnlineMusic.sources(this);
        ScrollView scroll=new ScrollView(this);
        LinearLayout box=vertical();scroll.addView(box);box.setPadding(dp(18),0,dp(18),dp(6));
        box.addView(label("仅添加可信脚本。脚本会获取歌曲信息并访问网络，优先使用新添加的音源。",13,sub,false));
        EditText link=new EditText(this);link.setSingleLine();link.setHint("HTTPS 音源链接");
        link.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_URI);box.addView(link);
        AlertDialog panel=new AlertDialog.Builder(this).setTitle("在线音源").setView(scroll).setPositiveButton("完成",null).create();
        box.addView(button("添加链接",()->{
            String url=link.getText().toString().trim();
            if(!OnlineMusic.https(url)){toast("请填写有效的 HTTPS 地址");return;}
            if(OnlineMusic.addSource(this,url,null)){panel.dismiss();showSources();}
            else toast("音源已存在或无法保存");
        }));
        box.addView(button("导入 JS 文件",()->{
            try{
                startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"),SCRIPT);
                panel.dismiss();
            }catch(ActivityNotFoundException e){toast("系统文件选择器不可用。");}
        }));
        for(int i=0;i<sources.length();i++){
            JSONObject item=sources.optJSONObject(i);
            if(item==null)continue;
            String name=item.optString("name");
            Uri uri=Uri.parse(name);
            LinearLayout row=horizontal();row.setGravity(Gravity.CENTER_VERTICAL);
            CheckBox enabled=new CheckBox(this);
            enabled.setText(item.has("code")?name:uri.getLastPathSegment()+" · "+uri.getHost());
            enabled.setChecked(item.optBoolean("enabled"));enabled.setMinHeight(dp(48));
            enabled.setOnCheckedChangeListener((button,checked)->{
                if(!OnlineMusic.editSource(this,name,checked))toast("音源已移除或保存失败");
            });
            row.addView(enabled,new LinearLayout.LayoutParams(0,-2,1));
            row.addView(button("删除",()->{
                new AlertDialog.Builder(this).setMessage("删除 "+name+"？").setNegativeButton("取消",null)
                    .setPositiveButton("删除",(d,w)->{
                        if(!OnlineMusic.editSource(this,name,null))toast("音源已移除或保存失败");
                        panel.dismiss();showSources();
                    }).show();
            }),wrap(60,48));
            box.addView(row);
        }
        panel.show();
    }

    private void importSource(Uri uri){
        if(!"content".equals(uri.getScheme()))return;
        Context application=getApplicationContext();
        worker.execute(()->{
            try{
                String name;
                try(android.database.Cursor cursor=application.getContentResolver().query(uri,new String[]{android.provider.OpenableColumns.DISPLAY_NAME},null,null,null)){
                    if(cursor==null||!cursor.moveToFirst())throw new IOException();
                    name=cursor.getString(0);
                }
                if(name==null||!name.toLowerCase(Locale.ROOT).endsWith(".js"))throw new IOException();
                String code=OnlineMusic.read(application.getContentResolver().openInputStream(uri));
                if(code.trim().isEmpty()||code.indexOf('\uFFFD')>=0)throw new IOException();
                boolean added=OnlineMusic.addSource(application,name,code);
                main.post(()->{if(!isFinishing()&&!isDestroyed()){if(added)showSources();else toast("音源已存在或无法保存");}});
            }catch(Exception e){main.post(()->{if(!isFinishing()&&!isDestroyed())toast("请选择不超过 2 MB 的 UTF-8 JS 文件。");});}
        });
    }

    private void refreshRows(){
        if(search==null)return;
        onlineTop.setVisibility(onlinePage?View.VISIBLE:View.GONE);
        libraryTop.setVisibility(queuePage||onlinePage?View.GONE:View.VISIBLE);
        selected(tabLibrary,!queuePage&&!onlinePage);selected(tabOnline,onlinePage);selected(tabQueue,queuePage);selected(tabStars,favoriteOnly);
        TrackSort sort=library.sort();
        sortButton.setText(sort.field.title+" "+(sort.ascending?"↑":"↓"));
        sortButton.setContentDescription("排序方式："+sort.field.title+"，"+(sort.ascending?"升序":"降序"));
        String q=search.getText().toString();
        ArrayList<MusicLibrary.Song> rows=new ArrayList<>();
        List<MusicLibrary.Song> songs=library.list();
        if(onlinePage)rows.addAll(results);
        else if(queuePage&&playback!=null){
            MusicLibrary.Song now=playback.current();
            if(now!=null)rows.add(now);
            for(String id:playback.upcoming()){
                MusicLibrary.Song s=playback.find(id);if(s!=null&&(now==null||!now.id.equals(id)))rows.add(s);
            }
        }else if(!queuePage)for(MusicLibrary.Song s:songs)
            if((!favoriteOnly||library.isFavorite(s.id))&&s.matches(q))rows.add(s);
        adapter.rows=rows;adapter.notifyDataSetChanged();
        libraryCount.setText(songs.size()+" 首歌曲");
        if(onlinePage){
            empty.setText(pending>0?"正在搜索…":submitted.isEmpty()?"搜索在线音乐":"没有找到歌曲");
            detail.setText(submitted.isEmpty()?"输入歌名或歌手。搜索会将关键词发送到音乐平台，播放时使用已启用的音源。":pending>0?"":"请检查网络或换个关键词。");
            importEmpty.setVisibility(View.GONE);
        }else if(queuePage){
            empty.setText("队列空着");detail.setText("播放曲库中的歌曲，或点歌曲菜单把它加到下一首。");importEmpty.setVisibility(View.GONE);
        }else if(songs.isEmpty()){
            empty.setText("把音乐带在身边");detail.setText("从系统文件选择器导入，无需账号，也不申请读取整个设备。");importEmpty.setVisibility(View.VISIBLE);
        }else{
            empty.setText(favoriteOnly&&q.trim().isEmpty()?"还没有收藏":"没找到匹配的歌曲");
            detail.setText(favoriteOnly&&q.trim().isEmpty()?"可在歌曲菜单里添加收藏。":"试试别的歌名、歌手或专辑。");
            importEmpty.setVisibility(View.GONE);
        }
        updateStatus();
    }
    private void updateStatus(){
        String value=importing?"正在复制到本机…":onlinePage?(pending>0&&!results.isEmpty()?"正在搜索更多平台…":""):status;
        if(playback!=null&&playback.error()!=null)value=playback.error();
        statusLine.setText(value);statusLine.setVisibility(value.isEmpty()?View.GONE:View.VISIBLE);
    }
    private void updatePlayback(){
        if(playback==null){mini.setVisibility(View.GONE);return;}
        if(playback.revision()!=revision){revision=playback.revision();refreshRows();}
        MusicLibrary.Song song=playback.current();
        mini.setVisibility(song==null?View.GONE:View.VISIBLE);
        if(song==null)return;
        miniTitle.setText(song.title);miniArtist.setText(playback.loading()?"正在缓冲…":song.artist);
        updateCover(miniCover,song);
        miniPlay.setText(playback.playing()?"暂停":"播放");
        if(dialog==null||!dialog.isShowing()||nowTitle==null)return;
        nowTitle.setText(song.title);nowArtist.setText(playback.error()!=null?playback.error():playback.loading()?"正在缓冲…":song.artist+(song.album.equals("未知专辑")?"":" · "+song.album));
        updateCover(nowCover,song);
        nowPlay.setText(playback.playing()?"暂停":"播放");
        nowShuffle.setText(playback.shuffled()?"随机：开":"随机：关");
        nowRepeat.setText(new String[]{"顺序","循环","单曲"}[playback.repeat()]);
        nowFavorite.setVisibility(song.online()?View.GONE:View.VISIBLE);
        nowSeek.setEnabled(!playback.loading()&&playback.duration()>0);
        nowFavorite.setText(library.isFavorite(song.id)?"取消收藏":"收藏");
        if(!seekHeld){
            nowSeek.setMax((int)Math.min(Integer.MAX_VALUE,playback.duration()));
            nowSeek.setProgress((int)Math.min(Integer.MAX_VALUE,playback.position()));
            nowTime.setText(time(playback.position())+"   /   "+time(playback.duration()));
        }
    }

    private final class SongAdapter extends BaseAdapter{
        ArrayList<MusicLibrary.Song> rows=new ArrayList<>();
        @Override public int getCount(){return rows.size();}
        @Override public Object getItem(int i){return rows.get(i);}
        @Override public long getItemId(int i){return rows.get(i).id.hashCode();}
        @Override public View getView(int i,View old,ViewGroup parent){
            Row row=old==null?new Row():(Row)old.getTag();
            MusicLibrary.Song song=rows.get(i);boolean current=playback!=null&&playback.current()!=null&&playback.current().id.equals(song.id);
            row.title.setText(song.title);row.title.setTextColor(current?accent:ink);
            row.detail.setText(song.artist+(song.online()?" · "+song.platform():song.album.equals("未知专辑")?"":" · "+song.album));
            row.button.setVisibility(song.online()&&(!queuePage||current)?View.GONE:View.VISIBLE);
            row.title.setContentDescription(song.title+"，"+song.artist);row.button.setContentDescription(song.title+" 的更多操作");
            updateCover(row.cover,song);row.frame.setOnClickListener(v->{
                if(playback==null){toast("播放器还没准备好，请稍后重试。");return;}
                if(queuePage){if(current)showNow();else playback.jump(song.id);}
                else if(onlinePage)playback.startOnline(song,rows);
                else {ArrayList<String> scope=new ArrayList<>();for(MusicLibrary.Song s:rows)scope.add(s.id);playback.start(song.id,scope);}
            });
            row.button.setOnClickListener(v->songMenu(row.button,song,current));
            return row.frame;
        }
    }
    private final class Row{
        final LinearLayout frame=horizontal();final TextView title=label("",15,ink,true);
        final TextView detail=label("",12,sub,false);final ImageView cover=cover(42);
        final Button button=button("⋯",()->{});
        Row(){
            frame.setTag(this);frame.setGravity(Gravity.CENTER_VERTICAL);frame.setPadding(dp(8),dp(3),dp(2),dp(3));
            frame.setMinimumHeight(dp(55));frame.setBackground(shape(raised,10,0));frame.addView(cover,wrap(42,42));
            LinearLayout metadata=vertical();metadata.setPadding(dp(10),0,0,0);
            title.setMaxLines(2);detail.setMaxLines(1);detail.setEllipsize(TextUtils.TruncateAt.END);
            metadata.addView(title);metadata.addView(detail);frame.addView(metadata,new LinearLayout.LayoutParams(0,-2,1));
            frame.addView(button,wrap(48,48));
        }
    }

    private void songMenu(View anchor,MusicLibrary.Song s,boolean current){
        PopupMenu menu=new PopupMenu(this,anchor);
        if(!queuePage)menu.getMenu().add(0,1,0,"下一首播放");
        if(!s.online())menu.getMenu().add(0,2,1,library.isFavorite(s.id)?"取消收藏":"收藏");
        if(queuePage&&!current)menu.getMenu().add(0,3,2,"从队列移除");
        menu.setOnMenuItemClickListener(item->{
            switch(item.getItemId()){
                case 1:if(playback!=null)playback.addNext(s.id);return true;
                case 2:favorite(s);return true;
                case 3:if(playback!=null)playback.removeNext(s.id);return true;
                default:return false;
            }
        });
        menu.show();
    }
    private void showSortMenu(View anchor){
        TrackSort current=library.sort();
        PopupMenu menu=new PopupMenu(this,anchor);
        for(int i=0;i<TrackSort.LIBRARY_FIELDS.length;i++){
            TrackSort.Field field=TrackSort.LIBRARY_FIELDS[i];
            menu.getMenu().add(0,i+1,i,field.title).setCheckable(true).setChecked(field==current.field);
        }
        menu.getMenu().add(1,10,10,"升序").setCheckable(true).setChecked(current.ascending);
        menu.getMenu().add(1,11,11,"降序").setCheckable(true).setChecked(!current.ascending);
        menu.setOnMenuItemClickListener(item->{
            int id=item.getItemId();
            TrackSort next;
            if(id>=1&&id<=TrackSort.LIBRARY_FIELDS.length)
                next=new TrackSort(TrackSort.LIBRARY_FIELDS[id-1],current.ascending);
            else if(id==10)next=new TrackSort(current.field,true);
            else if(id==11)next=new TrackSort(current.field,false);
            else return false;
            try{library.setSort(next);refreshRows();}
            catch(IOException e){toast("本机曲库无法保存。");}
            return true;
        });
        menu.show();
    }
    private void favorite(MusicLibrary.Song song){
        try{library.favorite(song.id);refreshRows();updatePlayback();}catch(IOException e){toast("本机曲库无法保存。");}
    }
    private void choose(boolean folder){
        if(importing||!library.healthy())return;
        try{
            Intent select=new Intent(folder?Intent.ACTION_OPEN_DOCUMENT_TREE:Intent.ACTION_OPEN_DOCUMENT)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            if(!folder){
                select.addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*");
                select.putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true);
            }
            startActivityForResult(select,folder?FOLDER:FILES);
        }catch(ActivityNotFoundException e){toast("系统文件选择器不可用。");}
    }
    @Override protected void onActivityResult(int code,int result,Intent data){
        super.onActivityResult(code,result,data);
        if(code==SCRIPT){
            if(result==RESULT_OK&&data!=null&&data.getData()!=null)importSource(data.getData());
            return;
        }
        if((code!=FILES&&code!=FOLDER)||result!=RESULT_OK||data==null||importing)return;
        ArrayList<Uri> selected=new ArrayList<>();
        if(data.getClipData()!=null)for(int i=0;i<data.getClipData().getItemCount();i++){
            Uri u=data.getClipData().getItemAt(i).getUri();if(u!=null)selected.add(u);
        }
        if(data.getData()!=null&&!selected.contains(data.getData()))selected.add(data.getData());
        if(selected.isEmpty())return;
        importing=true;updateStatus();
        worker.execute(()->{
            MusicLibrary.Imported in=library.importFiles(selected,code==FOLDER);
            main.post(()->{if(!isDestroyed()){importing=false;status=in.summary();refreshRows();}});
        });
    }

    private void showNow(){
        if(playback==null||playback.current()==null||dialog!=null&&dialog.isShowing())return;
        LinearLayout panel=vertical();panel.setPadding(dp(18),dp(6),dp(18),dp(10));
        nowCover=cover(160);LinearLayout.LayoutParams top=wrap(160,160);top.gravity=Gravity.CENTER_HORIZONTAL;
        top.bottomMargin=dp(12);panel.addView(nowCover,top);
        nowTitle=label("",22,ink,true);nowTitle.setGravity(Gravity.CENTER);panel.addView(nowTitle);
        nowArtist=label("",14,sub,false);nowArtist.setGravity(Gravity.CENTER);panel.addView(nowArtist);
        nowSeek=new SeekBar(this);nowSeek.setContentDescription("播放进度");panel.addView(nowSeek);
        nowTime=label("",12,sub,false);nowTime.setGravity(Gravity.CENTER);panel.addView(nowTime);
        nowSeek.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener(){
            @Override public void onStartTrackingTouch(SeekBar s){seekHeld=true;}
            @Override public void onStopTrackingTouch(SeekBar s){if(playback!=null)playback.seek(s.getProgress());seekHeld=false;}
            @Override public void onProgressChanged(SeekBar s,int progress,boolean fromUser){
                if(fromUser&&playback!=null&&playback.current()!=null){
                    nowTime.setText(time(progress)+"   /   "+time(playback.duration()));
                    if(!seekHeld)playback.seek(progress);
                }
            }
        });
        LinearLayout transport=horizontal();transport.setGravity(Gravity.CENTER);
        transport.addView(button("上一首",()->{if(playback!=null)playback.previous();}),wrap(85,52));
        nowPlay=button("播放",()->{if(playback!=null)playback.toggle();});transport.addView(nowPlay,wrap(85,52));
        transport.addView(button("下一首",()->{if(playback!=null)playback.next(false);}),wrap(85,52));panel.addView(transport);
        LinearLayout modes=horizontal();
        nowShuffle=button("随机",()->{if(playback!=null)playback.shuffle();});
        nowRepeat=button("顺序",()->{if(playback!=null)playback.cycle();});
        nowFavorite=button("收藏",()->{if(playback!=null&&playback.current()!=null)favorite(playback.current());});
        for(View v:new View[]{nowShuffle,nowRepeat,nowFavorite})modes.addView(v,new LinearLayout.LayoutParams(0,dp(48),1));
        panel.addView(modes);
        ScrollView scroll=new ScrollView(this);scroll.addView(panel);
        AlertDialog now=new AlertDialog.Builder(this).setTitle("正在播放").setView(scroll).setPositiveButton("完成",null).create();
        dialog=now;now.setOnDismissListener(d->{dialog=null;seekHeld=false;});now.show();updatePlayback();
    }

    private void hideKeyboard(){View f=getCurrentFocus();if(f!=null){
        ((InputMethodManager)getSystemService(INPUT_METHOD_SERVICE)).hideSoftInputFromWindow(f.getWindowToken(),0);f.clearFocus();
    }}
    private static String time(long ms){long sec=Math.max(0,ms/1000);return String.format(Locale.ROOT,"%d:%02d",sec/60,sec%60);}
    private void toast(String text){Toast.makeText(this,text,Toast.LENGTH_SHORT).show();}
    private LinearLayout vertical(){LinearLayout x=new LinearLayout(this);x.setOrientation(LinearLayout.VERTICAL);return x;}
    private LinearLayout horizontal(){LinearLayout x=new LinearLayout(this);x.setOrientation(LinearLayout.HORIZONTAL);return x;}
    private int dp(int n){return Math.round(n*getResources().getDisplayMetrics().density);}
    private LinearLayout.LayoutParams wrap(int w,int h){return new LinearLayout.LayoutParams(dp(w),dp(h));}
    private TextView label(String text,int sp,int color,boolean bold){
        TextView t=new TextView(this);t.setText(text);t.setTextColor(color);t.setTextSize(sp);if(bold)t.setTypeface(Typeface.DEFAULT,Typeface.BOLD);return t;
    }
    private Button button(String name,Runnable action){
        Button b=new Button(this);b.setText(name);b.setAllCaps(false);b.setTextSize(14);
        b.setMinHeight(dp(48));b.setMinimumHeight(dp(48));b.setMinWidth(0);b.setMinimumWidth(0);
        b.setPadding(dp(3),0,dp(3),0);b.setTextColor(ink);b.setOnClickListener(v->action.run());return b;
    }
    private void selected(Button b,boolean is){
        b.setTextColor(is?accent:sub);b.setSelected(is);
        if(is)b.setBackgroundTintList(ColorStateList.valueOf(raised));else b.setBackgroundTintList(null);
    }
    private GradientDrawable shape(int bg,int r,int border){
        GradientDrawable g=new GradientDrawable();g.setColor(bg);g.setCornerRadius(dp(r));if(border!=0)g.setStroke(dp(1),border);return g;
    }
    private ImageView cover(int size){
        ImageView img=new ImageView(this);img.setBackground(shape(0xFF38666B,8,0));img.setScaleType(ImageView.ScaleType.CENTER_CROP);
        img.setClipToOutline(true);img.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        img.setLayoutParams(wrap(size,size));return img;
    }
    private void updateCover(ImageView img,MusicLibrary.Song song){
        if(song.id.equals(img.getTag()))return;
        img.setTag(song.id);
        Bitmap bitmap=art.get(song.id);
        if(bitmap==null&&!song.online()){bitmap=BitmapFactory.decodeFile(library.cover(song).getPath());if(bitmap!=null)art.put(song.id,bitmap);}
        if(bitmap!=null)img.setImageBitmap(bitmap);
        else img.setImageResource(android.R.drawable.ic_media_play);
    }
    private static final class EditorInfoCompat {static final int DONE=android.view.inputmethod.EditorInfo.IME_ACTION_DONE;}
}

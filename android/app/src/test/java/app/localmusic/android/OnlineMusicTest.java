package app.localmusic.android;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;
import static org.junit.Assert.*;

public class OnlineMusicTest {
    @Test public void searchResultsDecodeMetadataAndSkipBadOrDuplicateRows() throws Exception {
        JSONObject data=new JSONObject("""
            {"abslist":[
                {"MUSICRID":"MUSIC_42","NAME":"Mozart&apos;s&nbsp;Lullaby", "ARTIST":"A\\\\\\\\u0026B",
                 "ALBUM":"&#x4F60;&#22909; &amp; &lt;", "DURATION":"135"},
                {"MUSICRID":"MUSIC_42","NAME":"Duplicate"}, {"NAME":"Missing ID"},
                {"MUSICRID":"MUSIC_43","SONGNAME":"Other", "ALBUM":"null"}]}
            """);
        List<MusicLibrary.Song> found=OnlineMusic.parse("kw",data);
        assertEquals(2,found.size());
        MusicLibrary.Song first=found.get(0);
        assertEquals("kw:42",first.id);
        assertEquals("Mozart's Lullaby",first.title);
        assertEquals("A&B",first.artist);
        assertEquals("你好 & <",first.album);
        assertEquals(135000,first.length);
        assertEquals("未知专辑",found.get(1).album);
        assertEquals("未知歌手",found.get(1).artist);
        assertEquals("42",info(first).getString("rid"));
        assertEquals("2:15",info(first).getString("interval"));
    }

    @Test public void platformsUseSeparateIdsAndCorrectUnitsForLX() throws Exception {
        MusicLibrary.Song wy=OnlineMusic.parse("wy",new JSONObject("""
                {"result":{"songs":[{"id":123,"name":"A","dt":135500,"ar":[{"name":"A"},{"name":"B"}]}]}}
                """)).get(0);
        MusicLibrary.Song tx=OnlineMusic.parse("tx",new JSONObject("""
                {"data":{"song":{"list":[{"songmid":"123","songname":"B","interval":136}]}}}
                """)).get(0);
        MusicLibrary.Song kg=OnlineMusic.parse("kg",new JSONObject("""
                {"data":{"lists":[{"FileHash":"abc","SongName":"<em>Mozart</em>","Duration":137}]}}
                """)).get(0);
        assertNotEquals(wy.id,tx.id);
        assertEquals("A, B",wy.artist);
        assertEquals(135500,wy.length);
        assertEquals(136000,tx.length);
        assertEquals(137000,kg.length);
        assertEquals("123",info(wy).getString("songId"));
        assertEquals("123",info(tx).getString("mid"));
        assertEquals("abc",info(kg).getString("FileHash"));
        assertEquals("Mozart",info(kg).getString("songName"));
    }

    private static JSONObject info(MusicLibrary.Song song) throws Exception {
        JSONObject request=new JSONObject(LXResolver.payload(song,"fixture"));
        JSONObject info=request.getJSONObject("musicInfo");
        assertEquals(song.id,request.getString("source")+":"+info.getString("songmid"));
        return info;
    }

    @Test public void onlyHttpsAndBoundedInputAreAccepted() throws Exception {
        assertTrue(OnlineMusic.https("https://example.org/source.js"));
        for(String invalid:new String[]{null,"http://example.org/x","https://user@example.org/x","file:///x","javascript:x","https:///"})
            assertFalse(OnlineMusic.https(invalid));
        assertEquals("ok",OnlineMusic.read(new ByteArrayInputStream(new byte[]{111,107})));
        assertThrows(IOException.class,()->OnlineMusic.read(new ByteArrayInputStream(new byte[OnlineMusic.LIMIT+1])));
    }

    @Test public void triesEnabledSourcesInOrderWithoutChangingSavedSettings() throws Exception {
        JSONArray saved=new JSONArray("""
                [{"name":"local.js","enabled":true}, {"name":"off.js","enabled":false},
                 null, {"name":"https://example.org/second.js","enabled":true}]
                """);
        var sources=LXResolver.enabledSources(saved);
        assertEquals("local.js",sources.remove().getString("name"));
        assertEquals("https://example.org/second.js",sources.remove().getString("name"));
        assertTrue(sources.isEmpty());
        assertEquals(4,saved.length());
    }

    @Test public void latestSearchReplacesQueuedWork() throws Exception {
        ThreadPoolExecutor executor=OnlineMusic.searchExecutor();
        int platforms=OnlineMusic.PLATFORMS.length;
        CountDownLatch running=new CountDownLatch(platforms),release=new CountDownLatch(1),latest=new CountDownLatch(platforms);
        AtomicInteger stale=new AtomicInteger();
        try {
            for(int i=0;i<platforms;i++)executor.execute(()->{
                running.countDown();
                try{release.await();}catch(InterruptedException e){Thread.currentThread().interrupt();}
            });
            assertTrue(running.await(5,TimeUnit.SECONDS));
            for(int i=0;i<platforms;i++)executor.execute(stale::incrementAndGet);
            assertEquals(0,executor.getQueue().remainingCapacity());
            executor.getQueue().clear();
            for(int i=0;i<platforms;i++)executor.execute(latest::countDown);
            release.countDown();
            assertTrue(latest.await(5,TimeUnit.SECONDS));
            assertEquals(0,stale.get());
        } finally { release.countDown();executor.shutdownNow(); }
    }

    @Test public void addingASourceKeepsExistingEntriesAndRejectsDuplicates() throws Exception {
        JSONArray saved=new JSONArray("[{\"name\":\"existing.js\",\"enabled\":false}]");
        JSONArray next=OnlineMusic.insertSource(saved,"new.js","source code");
        assertNotNull(next);
        assertEquals("new.js",next.getJSONObject(0).getString("name"));
        assertEquals("existing.js",next.getJSONObject(1).getString("name"));
        assertEquals(1,saved.length());
        assertNull(OnlineMusic.insertSource(next,"new.js","replacement"));
    }
}

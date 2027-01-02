package app.localmusic.android;

import java.util.Arrays;
import java.util.HashSet;
import org.junit.Test;
import static org.junit.Assert.*;

public class PlayQueueTest {
    @Test public void playNextMovePreviousAndRemove() {
        PlayQueue q=new PlayQueue();
        q.start("a",Arrays.asList("a","b","b","c"));
        q.playNext("c");
        assertEquals(Arrays.asList("c","b"),q.upcoming());
        assertEquals("c",q.next(true));
        assertEquals("a",q.previous());
        assertEquals("c",q.next(false));
        q.remove("b");
        assertTrue(q.upcoming().isEmpty());
        q.remove("c");
        assertEquals("c",q.current);
    }
    @Test public void shuffledRoundDoesNotRepeatAndOneRepeatsAutomaticallyOnly() {
        PlayQueue q=new PlayQueue();
        q.start("a",Arrays.asList("a","b","c","d"));
        q.toggleShuffle();q.repeat=0;
        HashSet<String> got=new HashSet<>();
        for(int i=0;i<3;i++) {
            String choice=q.next(true);assertNotEquals("a",choice);assertTrue(got.add(choice));
        }
        assertNull(q.next(true));
        q.start("b",Arrays.asList("a","b","c"));q.toggleShuffle();q.repeat=2;
        assertEquals("b",q.next(true));
        assertEquals("c",q.next(false));
    }

    @Test public void temporaryOnlineQueuePreservesLocalSnapshotAndHistory() throws Exception {
        PlayQueue q=new PlayQueue();
        q.start("a",Arrays.asList("a","b","c"));
        q.next(false);
        var saved=q.json(4259);
        q.start("wy:1",Arrays.asList("wy:1","tx:1","kw:2"));
        assertEquals("tx:1",q.next(true));
        assertEquals("wy:1",q.previous());
        q.remove("tx:1");
        assertEquals(Arrays.asList("kw:2"),q.upcoming());
        PlayQueue restored=PlayQueue.read(saved);
        assertEquals(4259,saved.getLong("position"));
        assertEquals("b",restored.current);
        assertEquals(Arrays.asList("c"),restored.upcoming());
        assertEquals("a",restored.previous());
    }
}

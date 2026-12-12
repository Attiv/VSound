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
}

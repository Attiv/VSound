package app.localmusic.android;

import java.util.Arrays;
import java.util.List;
import org.junit.Test;
import static org.junit.Assert.*;

public class TrackSortTest {
    private static MusicLibrary.Song song(String id, String title, String artist, String album,
                                           long length, int trackNumber) {
        return new MusicLibrary.Song(id, id + ".mp3", title, artist, album, length, trackNumber);
    }

    private static List<String> titles(TrackSort sort, List<MusicLibrary.Song> songs) {
        java.util.ArrayList<String> result = new java.util.ArrayList<>();
        for (MusicLibrary.Song song : sort.sorted(songs)) result.add(song.title);
        return result;
    }

    @Test public void titleSortsChineseByPinyinAndNumbersNaturally() {
        List<MusicLibrary.Song> songs = Arrays.asList(
                song("1", "周杰伦", "A", "B", 1000, 0),
                song("2", "歌曲10", "A", "B", 1000, 0),
                song("3", "阿刁", "A", "B", 1000, 0),
                song("4", "歌曲2", "A", "B", 1000, 0),
                song("5", "告白气球", "A", "B", 1000, 0));
        assertEquals(Arrays.asList("阿刁", "告白气球", "歌曲2", "歌曲10", "周杰伦"),
                titles(new TrackSort(TrackSort.Field.TITLE, true), songs));
        assertEquals(Arrays.asList("周杰伦", "歌曲10", "歌曲2", "告白气球", "阿刁"),
                titles(new TrackSort(TrackSort.Field.TITLE, false), songs));
    }

    @Test public void artistSortGroupsByAlbumThenTrack() {
        List<MusicLibrary.Song> songs = Arrays.asList(
                song("1", "晴天", "周杰伦", "叶惠美", 1000, 2),
                song("2", "以父之名", "周杰伦", "叶惠美", 1000, 1),
                song("3", "稻香", "周杰伦", "魔杰座", 1000, 1),
                song("4", "阿刁", "赵雷", "无法长大", 1000, 3),
                song("5", "成都", "赵雷", "无法长大", 1000, 1));
        assertEquals(Arrays.asList("成都", "阿刁", "稻香", "以父之名", "晴天"),
                titles(new TrackSort(TrackSort.Field.ARTIST, true), songs));
        assertEquals(Arrays.asList("晴天", "以父之名", "稻香", "阿刁", "成都"),
                titles(new TrackSort(TrackSort.Field.ARTIST, false), songs));
    }

    @Test public void albumSortKeepsTrackOrderAndPutsUnknownNumbersLast() {
        List<MusicLibrary.Song> songs = Arrays.asList(
                song("1", "无编号", "A", "同名专辑", 1000, 0),
                song("2", "第二首", "A", "同名专辑", 1000, 2),
                song("3", "第一首", "A", "同名专辑", 1000, 1),
                song("4", "别的专辑", "A", "另一张", 1000, 1));
        assertEquals(Arrays.asList("别的专辑", "第一首", "第二首", "无编号"),
                titles(new TrackSort(TrackSort.Field.ALBUM, true), songs));
    }

    @Test public void durationSortUsesTieBreakers() {
        List<MusicLibrary.Song> songs = Arrays.asList(
                song("1", "长歌", "A", "B", 300_000, 0),
                song("2", "短歌", "A", "B", 60_000, 0),
                song("3", "同长B", "A", "B", 120_000, 0),
                song("4", "同长A", "A", "B", 120_000, 0));
        assertEquals(Arrays.asList("短歌", "同长A", "同长B", "长歌"),
                titles(new TrackSort(TrackSort.Field.DURATION, true), songs));
        assertEquals(Arrays.asList("长歌", "同长B", "同长A", "短歌"),
                titles(new TrackSort(TrackSort.Field.DURATION, false), songs));
    }

    @Test public void fieldKeyRoundTripsAndUnknownFallsBack() {
        assertEquals(TrackSort.Field.ARTIST, TrackSort.Field.fromKey("artist"));
        assertNull(TrackSort.Field.fromKey("unknown"));
        assertEquals(new TrackSort(TrackSort.Field.ALBUM, false), new TrackSort(TrackSort.Field.ALBUM, false));
    }
}
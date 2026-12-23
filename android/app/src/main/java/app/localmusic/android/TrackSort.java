package app.localmusic.android;

import java.text.Collator;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

final class TrackSort {
    enum Field {
        TITLE("title", "歌曲名"),
        ARTIST("artist", "歌手"),
        ALBUM("album", "专辑"),
        DURATION("duration", "时长");

        final String key, title;

        Field(String key, String title) {
            this.key = key;
            this.title = title;
        }

        static Field fromKey(String key) {
            for (Field field : values()) if (field.key.equals(key)) return field;
            return null;
        }
    }

    static final Field[] LIBRARY_FIELDS = {Field.TITLE, Field.ARTIST, Field.ALBUM, Field.DURATION};
    static final TrackSort DEFAULT = new TrackSort(Field.TITLE, true);

    final Field field;
    final boolean ascending;

    TrackSort(Field field, boolean ascending) {
        this.field = field == null ? Field.TITLE : field;
        this.ascending = ascending;
    }

    ArrayList<MusicLibrary.Song> sorted(List<MusicLibrary.Song> songs) {
        ArrayList<MusicLibrary.Song> copy = new ArrayList<>(songs);
        Collator collator = Collator.getInstance(Locale.SIMPLIFIED_CHINESE);
        collator.setStrength(Collator.SECONDARY);
        copy.sort((a, b) -> {
            int result = compare(a, b, field, collator);
            if (result == 0) return a.id.compareTo(b.id);
            return ascending ? result : -result;
        });
        return copy;
    }

    private static int compare(MusicLibrary.Song a, MusicLibrary.Song b, Field field, Collator collator) {
        switch (field) {
            case ARTIST:
                return firstNonSame(
                        compareText(a.artist, b.artist, collator),
                        compareText(a.album, b.album, collator),
                        compareTrackPosition(a, b),
                        compareText(a.title, b.title, collator));
            case ALBUM:
                return firstNonSame(
                        compareText(a.album, b.album, collator),
                        compareText(a.artist, b.artist, collator),
                        compareTrackPosition(a, b),
                        compareText(a.title, b.title, collator));
            case DURATION:
                return firstNonSame(
                        Long.compare(duration(a), duration(b)),
                        compareText(a.title, b.title, collator),
                        compareText(a.artist, b.artist, collator));
            case TITLE:
            default:
                return firstNonSame(
                        compareText(a.title, b.title, collator),
                        compareText(a.artist, b.artist, collator),
                        compareText(a.album, b.album, collator),
                        compareTrackPosition(a, b));
        }
    }

    /// Missing track numbers (0) are treated as unknown and ordered after numbered tracks.
    private static int compareTrackPosition(MusicLibrary.Song a, MusicLibrary.Song b) {
        if (a.trackNumber == b.trackNumber) return 0;
        if (a.trackNumber == 0) return 1;
        if (b.trackNumber == 0) return -1;
        return Integer.compare(a.trackNumber, b.trackNumber);
    }

    private static long duration(MusicLibrary.Song song) {
        return Math.max(0L, song.length);
    }

    /// Matches the shared Swift sorter: pinyin-aware text order plus natural
    /// number ordering so "歌曲2" comes before "歌曲10".
    private static int compareText(String left, String right, Collator collator) {
        String a = normalize(left), b = normalize(right);
        int i = 0, j = 0;
        while (i < a.length() && j < b.length()) {
            boolean digitsA = isDigit(a.charAt(i));
            boolean digitsB = isDigit(b.charAt(j));
            if (digitsA && digitsB) {
                int startA = i, startB = j;
                while (i < a.length() && isDigit(a.charAt(i))) i++;
                while (j < b.length() && isDigit(b.charAt(j))) j++;
                int result = compareDigits(a.substring(startA, i), b.substring(startB, j));
                if (result != 0) return result;
            } else if (!digitsA && !digitsB) {
                int startA = i, startB = j;
                while (i < a.length() && !isDigit(a.charAt(i))) i++;
                while (j < b.length() && !isDigit(b.charAt(j))) j++;
                int result = sign(collator.compare(a.substring(startA, i), b.substring(startB, j)));
                if (result != 0) return result;
            } else {
                int result = sign(collator.compare(a.substring(i), b.substring(j)));
                return result != 0 ? result : (digitsA ? -1 : 1);
            }
        }
        return sign(collator.compare(a.substring(i), b.substring(j)));
    }

    private static String normalize(String value) {
        String text = value == null ? "" : value;
        return Normalizer.normalize(text, Normalizer.Form.NFKC).toLowerCase(Locale.ROOT);
    }

    private static boolean isDigit(char c) {
        return c >= '0' && c <= '9';
    }

    private static int compareDigits(String a, String b) {
        int i = 0, j = 0;
        while (i < a.length() - 1 && a.charAt(i) == '0') i++;
        while (j < b.length() - 1 && b.charAt(j) == '0') j++;
        String left = a.substring(i), right = b.substring(j);
        if (left.length() != right.length()) return Integer.compare(left.length(), right.length());
        return sign(left.compareTo(right));
    }

    private static int firstNonSame(int... results) {
        for (int result : results) if (result != 0) return result;
        return 0;
    }

    private static int sign(int value) {
        return value == 0 ? 0 : (value < 0 ? -1 : 1);
    }

    @Override public boolean equals(Object other) {
        if (!(other instanceof TrackSort)) return false;
        TrackSort sort = (TrackSort) other;
        return field == sort.field && ascending == sort.ascending;
    }

    @Override public int hashCode() {
        return 31 * field.hashCode() + (ascending ? 1 : 0);
    }
}
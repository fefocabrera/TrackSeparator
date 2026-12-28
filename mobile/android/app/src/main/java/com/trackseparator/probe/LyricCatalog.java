package com.trackseparator.probe;

import android.content.ComponentName;
import android.content.Context;
import android.media.MediaMetadata;
import android.media.session.MediaController;
import android.media.session.MediaSessionManager;
import android.media.session.PlaybackState;
import android.os.SystemClock;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import javax.net.ssl.HttpsURLConnection;
import org.json.JSONObject;
import org.json.JSONArray;

final class LyricCatalog {
    private static final int CATALOG_RESPONSE_LIMIT = 2 * 1024 * 1024;
    record Song(String title, String artist, String album, double duration) {}
    record Clock(Song song, double seconds, float speed, long capturedAt, TimedLyrics lyrics) {
        double at(long elapsed) {
            return seconds + (elapsed - capturedAt) * speed / 1000;
        }
        String current(long elapsed) {
            return lyrics.at(at(elapsed));
        }
    }
    private final Context context;
    private final URI endpoint;
    private Song previous;
    private TimedLyrics lyrics;
    volatile Clock clock;
    volatile Song detected;

    LyricCatalog(Context context, String endpoint) {
        this.context = context;
        this.endpoint = URI.create(endpoint);
        if (!"https".equalsIgnoreCase(this.endpoint.getScheme()) || this.endpoint.getHost() == null
                || this.endpoint.getRawQuery() != null || this.endpoint.getFragment() != null)
            throw new IllegalArgumentException("Ingresá una URL HTTPS sin parámetros.");
    }

    void update() {
        detected = null;
        try {
            var manager = context.getSystemService(MediaSessionManager.class);
            var sessions = manager.getActiveSessions(new ComponentName(context, MediaAccess.class));
            MediaController player = null;
            for (var session : sessions) {
                var state = session.getPlaybackState();
                if (state == null || state.getState() != PlaybackState.STATE_PLAYING) continue;
                if (player != null) { clock = null; return; }
                player = session;
            }
            if (player == null || player.getMetadata() == null) { clock = null; return; }
            var metadata = player.getMetadata();
            var state = player.getPlaybackState();
            String title = metadata.getString(MediaMetadata.METADATA_KEY_TITLE);
            String artist = metadata.getString(MediaMetadata.METADATA_KEY_ARTIST);
            if (title == null || artist == null || title.isBlank() || artist.isBlank() ||
                    state == null || state.getPosition() < 0) { clock = null; return; }
            String album = metadata.getString(MediaMetadata.METADATA_KEY_ALBUM);
            Song song = new Song(title.strip(), artist.strip(), album == null ? "" : album.strip(),
                    metadata.getLong(MediaMetadata.METADATA_KEY_DURATION) / 1000.0);
            detected = song;
            if (!song.equals(previous)) {
                clock = null;
                lyrics = fetch(song);
                previous = song;
            }
            if (lyrics != null)
                clock = new Clock(song, state.getPosition() / 1000.0, state.getPlaybackSpeed(),
                        state.getLastPositionUpdateTime(), lyrics);
        } catch (Exception error) {
            clock = null;
        }
    }

    private TimedLyrics fetch(Song song) throws Exception {
        boolean lrclib = endpoint.toString().equals("https://lrclib.net/api/search");
        String query = (lrclib ? "?track_name=" : "?title=")
                + URLEncoder.encode(song.title(), StandardCharsets.UTF_8)
                + (lrclib ? "&artist_name=" : "&artist=")
                + URLEncoder.encode(song.artist(), StandardCharsets.UTF_8);
        var connection = (HttpsURLConnection) URI.create(endpoint + query).toURL().openConnection();
        connection.setConnectTimeout(5000);
        connection.setReadTimeout(5000);
        connection.setInstanceFollowRedirects(false);
        connection.setRequestProperty("User-Agent",
                "TrackSeparator (https://github.com/fefocabrera/TrackSeparator)");
        try (var body = connection.getInputStream()) {
            byte[] payload = body.readNBytes(CATALOG_RESPONSE_LIMIT + 1);
            if (payload.length > CATALOG_RESPONSE_LIMIT) return null;
            var data = new String(payload, StandardCharsets.UTF_8);
            if (lrclib) {
                var rows = new JSONArray(data);
                String candidate = "";
                int best = -1;
                boolean ambiguous = false;
                for (int i = 0; i < rows.length(); i++) {
                    var row = rows.optJSONObject(i);
                    if (row == null || !song.title().equalsIgnoreCase(row.optString("trackName")) ||
                            !song.artist().equalsIgnoreCase(row.optString("artistName"))) continue;
                    String entry = row.optString("syncedLyrics", "");
                    if (entry.isBlank()) continue;
                    boolean timed = song.duration() > 0 && Math.abs(row.optDouble("duration", -100) - song.duration()) <= 2;
                    boolean albumMatch = !song.album().isBlank() && song.album().equalsIgnoreCase(row.optString("albumName"));
                    int rank = (timed ? 2 : 0) + (albumMatch ? 1 : 0);
                    if (rank > best) {
                        best = rank;
                        candidate = entry;
                        ambiguous = false;
                    } else if (rank == best && !candidate.equals(entry)) {
                        ambiguous = true;
                    }
                }
                return candidate.isBlank() || (ambiguous && best < 2) ? null : new TimedLyrics(candidate);
            }
            var json = new JSONObject(data);
            if (!song.title().equalsIgnoreCase(json.optString("title")) ||
                    !song.artist().equalsIgnoreCase(json.optString("artist"))) return null;
            String lrc = json.optString("lrc");
            return lrc.isBlank() ? null : new TimedLyrics(lrc);
        } finally {
            connection.disconnect();
        }
    }
}

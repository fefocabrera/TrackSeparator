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
    record Song(String title, String artist) {}
    record Clock(Song song, double seconds, float speed, long capturedAt, TimedLyrics lyrics) {
        String current() {
            return lyrics.at(seconds + (SystemClock.elapsedRealtime() - capturedAt) * speed / 1000);
        }
    }
    private final Context context;
    private final URI endpoint;
    private Song previous;
    private TimedLyrics lyrics;
    volatile Clock clock;

    LyricCatalog(Context context, String endpoint) {
        this.context = context;
        this.endpoint = URI.create(endpoint);
        if (!"https".equalsIgnoreCase(this.endpoint.getScheme()) || this.endpoint.getHost() == null
                || this.endpoint.getRawQuery() != null || this.endpoint.getFragment() != null)
            throw new IllegalArgumentException("Ingresá una URL HTTPS sin parámetros.");
    }

    void update() {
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
            Song song = new Song(title.strip(), artist.strip());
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
            var data = new String(body.readNBytes(256 * 1024), StandardCharsets.UTF_8);
            if (lrclib) {
                var rows = new JSONArray(data);
                String candidate = "";
                for (int i = 0; i < rows.length(); i++) {
                    var row = rows.optJSONObject(i);
                    if (row == null || !song.title().equalsIgnoreCase(row.optString("trackName")) ||
                            !song.artist().equalsIgnoreCase(row.optString("artistName"))) continue;
                    String entry = row.optString("syncedLyrics", "");
                    if (entry.isBlank()) continue;
                    if (!candidate.isEmpty() && !candidate.equals(entry)) return null;
                    candidate = entry;
                }
                return candidate.isBlank() ? null : new TimedLyrics(candidate);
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

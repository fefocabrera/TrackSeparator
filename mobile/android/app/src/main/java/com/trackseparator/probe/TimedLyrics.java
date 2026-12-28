package com.trackseparator.probe;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.regex.Pattern;

final class TimedLyrics {
    private static final Pattern STAMP = Pattern.compile("\\[(\\d+):(\\d{2}(?:\\.\\d+)?)\\]");
    private static final Pattern OFFSET = Pattern.compile("\\[offset:([+-]?\\d+)\\]", Pattern.CASE_INSENSITIVE);
    private record Line(double time, String text) {}
    record ContextLines(String previous, String current, String next, String following) {
        static final ContextLines EMPTY = new ContextLines("", "", "", "");
    }
    private final List<Line> lines;
    private double correction;
    private long lastEvidence = Long.MIN_VALUE;

    TimedLyrics(String source) {
        var offset = OFFSET.matcher(source);
        double adjustment = offset.find() ? Double.parseDouble(offset.group(1)) / 1000 : 0;
        var parsed = new ArrayList<Line>();
        for (String entry : source.split("\\R")) {
            String text = STAMP.matcher(entry).replaceAll("").strip();
            if (text.isEmpty()) continue;
            var matches = STAMP.matcher(entry);
            while (matches.find()) {
                double seconds = Double.parseDouble(matches.group(1)) * 60
                        + Double.parseDouble(matches.group(2)) + adjustment;
                parsed.add(new Line(seconds, text));
            }
        }
        parsed.sort(Comparator.comparingDouble(Line::time));
        if (parsed.isEmpty()) throw new IllegalArgumentException("El archivo no tiene marcas de tiempo LRC.");
        var adjusted = new ArrayList<Line>();
        for (int i = 0; i < parsed.size(); i++) {
            Line line = parsed.get(i);
            double delay = i == 0 ? 0 : parsed.get(i - 1).text().strip().split("\\s+").length >= 7 ? .8 : .45;
            adjusted.add(new Line(line.time() + delay, line.text()));
        }
        adjusted.sort(Comparator.comparingDouble(Line::time));
        lines = List.copyOf(adjusted);
    }

    String at(double seconds) {
        return contextAt(seconds).current();
    }

    ContextLines contextAt(double seconds) {
        seconds -= correction;
        int left = 0, right = lines.size();
        while (left < right) {
            int middle = (left + right) >>> 1;
            if (lines.get(middle).time <= seconds) left = middle + 1;
            else right = middle;
        }
        int current = left - 1;
        return new ContextLines(textAt(current - 1), textAt(current), textAt(current + 1), textAt(current + 2));
    }

    private String textAt(int index) {
        return index >= 0 && index < lines.size() ? lines.get(index).text() : "";
    }

    void observe(long captureTime, double seconds, String text) {
        if (captureTime <= lastEvidence) return;
        lastEvidence = captureTime;
        String[] heard = tokens(text);
        if (heard.length < 3) return;
        Double match = null;
        for (Line line : lines) {
            if (Math.abs(line.time() + correction - seconds) > 2) continue;
            String[] candidate = tokens(line.text());
            if (candidate.length < 3) continue;
            int same = 0;
            for (int i = 0; i < Math.min(4, Math.min(candidate.length, heard.length)); i++)
                if (candidate[i].equals(heard[i])) same++;
            if (same < 3) continue;
            if (match != null) return;
            match = line.time();
        }
        if (match != null)
            correction += Math.max(-.2, Math.min(.2, (seconds - match - correction) * .35));
    }

    private static String[] tokens(String text) {
        return java.text.Normalizer.normalize(text, java.text.Normalizer.Form.NFKD)
                .replaceAll("\\p{M}+", "").toLowerCase(java.util.Locale.ROOT)
                .split("[^\\p{L}\\p{N}]+");
    }
}

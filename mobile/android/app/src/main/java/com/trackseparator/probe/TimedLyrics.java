package com.trackseparator.probe;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.regex.Pattern;

final class TimedLyrics {
    private static final Pattern STAMP = Pattern.compile("\\[(\\d+):(\\d{2}(?:\\.\\d+)?)\\]");
    private static final Pattern OFFSET = Pattern.compile("\\[offset:([+-]?\\d+)\\]", Pattern.CASE_INSENSITIVE);
    private record Line(double time, String text) {}
    private final List<Line> lines;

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
        lines = List.copyOf(parsed);
    }

    String at(double seconds) {
        int left = 0, right = lines.size();
        while (left < right) {
            int middle = (left + right) >>> 1;
            if (lines.get(middle).time <= seconds) left = middle + 1;
            else right = middle;
        }
        return left == 0 ? "" : lines.get(left - 1).text;
    }
}

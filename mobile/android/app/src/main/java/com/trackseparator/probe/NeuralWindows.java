package com.trackseparator.probe;

import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.atomic.AtomicLong;

final class NeuralWindows {
    record Window(short[] pcm, long firstMs) {}
    private final short[] buffer;
    private final ArrayBlockingQueue<Window> queue = new ArrayBlockingQueue<>(1);
    private int filled;
    private long first;
    final AtomicLong dropped = new AtomicLong();

    NeuralWindows(int samples) { buffer = new short[samples]; }

    void accept(short[] pcm, int count, long ms) {
        if (count < 0 || count > pcm.length) throw new IllegalArgumentException("PCM");
        for (int at = 0; at < count;) {
            if (filled == 0) first = ms;
            int copy = Math.min(count - at, buffer.length - filled);
            System.arraycopy(pcm, at, buffer, filled, copy);
            filled += copy; at += copy;
            if (filled == buffer.length) {
                if (!queue.offer(new Window(buffer.clone(), first))) dropped.incrementAndGet();
                filled = 0;
            }
        }
    }

    Window take() throws InterruptedException { return queue.take(); }
    void clear() { queue.clear(); }
}

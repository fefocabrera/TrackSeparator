package com.trackseparator.probe;

import java.io.*;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.HexFormat;

public final class ModelWeightsCheck {
    public static void main(String[] args) throws Exception {
        Path dir = Files.createTempDirectory("weights-check-");
        File target = dir.resolve("weights.gguf").toFile();
        byte[] bytes = {1, 2, 3, 4};
        String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        try {
            ModelWeights.install(new ByteArrayInputStream(bytes), target, bytes.length, hash);
            if (!ModelWeights.valid(target, bytes.length, hash)) throw new AssertionError("valid cache rejected");
            bad(target, new byte[]{1, 2, 3}, 4, hash);
            bad(target, new byte[]{1, 2, 3, 4, 5}, 4, hash);
            bad(target, new byte[]{1, 2, 3, 9}, 4, hash);
            Thread.currentThread().interrupt();
            try {
                ModelWeights.install(new ByteArrayInputStream(bytes), target, 4, hash);
                throw new AssertionError("interrupted publication accepted");
            } catch (InterruptedIOException expected) { Thread.interrupted(); }
            if (!ModelWeights.valid(target, bytes.length, hash)) throw new AssertionError("valid target was overwritten");
            // A connection that breaks after the first bytes must never publish a partial file.
            InputStream broken = new InputStream() {
                int calls;
                @Override public int read() throws IOException { throw new IOException("network disconnected"); }
                @Override public int read(byte[] buffer) throws IOException {
                    if (calls++ > 0) throw new IOException("network disconnected");
                    buffer[0] = 1; return 1;
                }
            };
            try {
                ModelWeights.install(broken, target, 4, hash);
                throw new AssertionError("broken stream accepted");
            } catch (IOException expected) {}
            InputStream interrupted = new ByteArrayInputStream(bytes) {
                @Override public int read(byte[] buffer) throws IOException {
                    int count = super.read(buffer);
                    Thread.currentThread().interrupt();
                    return count;
                }
            };
            try {
                ModelWeights.install(interrupted, target, 4, hash);
                throw new AssertionError("mid-transfer cancel accepted");
            } catch (InterruptedIOException expected) { Thread.interrupted(); }
            if (!ModelWeights.valid(target, bytes.length, hash)) throw new AssertionError("valid target lost");
            try (var files = Files.list(dir)) {
                if (files.count() != 1) throw new AssertionError("temporary files leaked");
            }
            Files.write(target.toPath(), new byte[]{1, 2, 3, 9});
            if (ModelWeights.valid(target, 4, hash)) throw new AssertionError("corrupted cache accepted");
            System.out.println("9 weights-cache checks passed");
        } finally {
            Files.deleteIfExists(target.toPath());
            Files.deleteIfExists(dir);
        }
    }
    private static void bad(File target, byte[] bytes, int size, String hash) throws Exception {
        try {
            ModelWeights.install(new ByteArrayInputStream(bytes), target, size, hash);
            throw new AssertionError("invalid weights accepted");
        } catch (IOException expected) {}
        if (!ModelWeights.valid(target, size, hash)) throw new AssertionError("verified file lost");
    }
}

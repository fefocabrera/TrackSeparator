package com.trackseparator.probe;

import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.security.*;
import java.util.HexFormat;

/** Weights-only distribution; nothing captured by the audio pipeline is ever sent here. */
final class ModelWeights {
    static final String SIX_NAME = "htdemucs_6s-27M-v1.0-F16.gguf";
    static final String SIX_HASH = "37f766646feb272ab022d83f054f0d395f7326915b3edd72535adb7c432aba13";
    static final long SIX_SIZE = 74318816;
    static final String SIX_URL = "https://huggingface.co/thepatch/htdemucs-GGUF/resolve/2108da44a1102a16b96046977fd4c079435a072c/" + SIX_NAME;

    private ModelWeights() {}

    static boolean valid(File file, long size, String hash) throws IOException, NoSuchAlgorithmException {
        if (!file.isFile() || file.length() != size) return false;
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        try (InputStream input = new FileInputStream(file)) {
            byte[] buffer = new byte[65536];
            for (int n; (n = input.read(buffer)) != -1;) {
                checkInterrupted();
                sha.update(buffer, 0, n);
            }
        }
        return hash.equals(HexFormat.of().formatHex(sha.digest()));
    }

    static void fetchSix(File target) throws Exception {
        // installSix serializes requests. Remove leftovers from any process killed mid-transfer.
        File[] abandoned = target.getParentFile().listFiles((directory, name) ->
                name.startsWith("htdemucs-6s-") && name.endsWith(".part"));
        if (abandoned != null) {
            for (File part : abandoned) Files.deleteIfExists(part.toPath());
        }
        checkInterrupted();
        if (valid(target, SIX_SIZE, SIX_HASH)) return;
        HttpURLConnection connection = (HttpURLConnection) new URI(SIX_URL).toURL().openConnection();
        try {
            connection.setConnectTimeout(15000);
            connection.setReadTimeout(15000);
            connection.setInstanceFollowRedirects(true);
            if (connection.getResponseCode() != 200 || !"https".equals(connection.getURL().getProtocol()))
                throw new IOException("No se pudieron descargar los pesos HTDemucs");
            long contentLength = connection.getContentLengthLong();
            if (contentLength != -1 && contentLength != SIX_SIZE)
                throw new IOException("Tamaño de modelo inesperado");
            try (InputStream input = connection.getInputStream()) {
                install(input, target, SIX_SIZE, SIX_HASH);
            }
        } finally {
            connection.disconnect();
        }
    }

    /** Verify before atomic publication. Leave any existing target untouched on error/interruption. */
    static void install(InputStream input, File target, long size, String hash) throws Exception {
        File temp = File.createTempFile("htdemucs-6s-", ".part", target.getParentFile());
        try {
            MessageDigest sha = MessageDigest.getInstance("SHA-256");
            long total = 0;
            try (OutputStream output = new FileOutputStream(temp)) {
                byte[] buffer = new byte[65536];
                for (int n; (n = input.read(buffer)) != -1;) {
                    checkInterrupted();
                    total += n;
                    if (total > size) throw new IOException("Pesos incompatibles");
                    sha.update(buffer, 0, n);
                    output.write(buffer, 0, n);
                }
            }
            checkInterrupted();
            if (total != size || !hash.equals(HexFormat.of().formatHex(sha.digest())))
                throw new IOException("Pesos HTDemucs inválidos");
            Files.move(temp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE);
        } finally { temp.delete(); }
    }

    private static void checkInterrupted() throws InterruptedIOException {
        if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException("Descarga cancelada");
    }
}

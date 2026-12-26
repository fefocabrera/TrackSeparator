package com.trackseparator.probe;
public final class NeuralWindowsCheck {
    public static void main(String[] args) throws Exception {
        NeuralWindows windows = new NeuralWindows(4);
        windows.accept(new short[]{1,2}, 2, 12);
        windows.accept(new short[]{3,4,5,6,7,8}, 6, 13);
        if (windows.dropped.get() != 1) throw new AssertionError("overflow not counted");
        NeuralWindows.Window saved = windows.take();
        if (saved.firstMs() != 12 || !java.util.Arrays.equals(saved.pcm(), new short[]{1,2,3,4})) throw new AssertionError("window order");
        windows.accept(new short[]{9,10,11,12},4,14);
        if (!java.util.Arrays.equals(windows.take().pcm(), new short[]{9,10,11,12})) throw new AssertionError("queue recovery");
        windows.accept(new short[]{1,2,3,4},4,15);
        windows.clear();
        windows.accept(new short[]{7,8,9,10},4,16);
        if (windows.take().firstMs()!=16) throw new AssertionError("clear failed");
        System.out.println("4 bounded window checks passed");
    }
}

/// Headless UiHost: runs the UI without a window (self-test, CI, non-Windows builds).
module ui.host.headless;

import core.sync.mutex : Mutex;
import modules.infra.logging : logInfo, logWarning;
import ui.context;

final class HeadlessHost : UiHost
{
    private Mutex lock;
    private void delegate()[] queue;
    bool dirty = true;
    string[] messages; /// title: body of every message box shown
    float width = 1280, height = 820;
    float zoom = 1.0f;
    bool maximized;
    bool inspector;

    this() @trusted
    {
        lock = new Mutex();
    }

    void message(string title, string body) @trusted
    {
        messages ~= title ~ ": " ~ body;
        logInfo("[headless message] " ~ title ~ ": " ~ body);
    }

    bool confirm(string title, string body) @trusted
    {
        logInfo("[headless confirm → no] " ~ title ~ ": " ~ body);
        return false;
    }

    void requestRebuild() @trusted nothrow
    {
        dirty = true;
    }

    void post(void delegate() dg) @trusted nothrow
    {
        try
            synchronized (lock)
                queue ~= dg;
        catch (Exception)
        {
        }
    }

    void setClipboard(string text) @trusted
    {
    }

    float viewportWidth() @trusted nothrow
    {
        return width;
    }

    float viewportHeight() @trusted nothrow
    {
        return height;
    }

    void themeChanged(bool dark) @trusted nothrow
    {
    }

    bool captureScreenshotPng(out ubyte[] pngBytes, out ubyte[] rgba, out uint w, out uint h) @trusted
    {
        import dew.screenshot : encodeRgbaToPng;

        w = 32;
        h = 20;
        rgba.length = w * h * 4;
        rgba[] = 200;
        pngBytes = encodeRgbaToPng(rgba, w, h);
        return pngBytes.length > 0;
    }

    bool copyScreenshotToClipboard(const(ubyte)[] rgba, uint w, uint h) @trusted
    {
        return rgba.length > 0 && w > 0 && h > 0;
    }

    string browseFolder(string title, string initialDir) @trusted
    {
        return initialDir;
    }

    void minimizeWindow() @trusted nothrow
    {
    }

    void toggleMaximizeWindow() @trusted nothrow
    {
        maximized = !maximized;
    }

    void closeWindow() @trusted nothrow
    {
    }

    bool isWindowMaximized() @trusted nothrow
    {
        return maximized;
    }

    float uiZoom() @trusted nothrow
    {
        return zoom;
    }

    void setUiZoom(float z) @trusted
    {
        zoom = z;
    }

    void toggleInspector() @trusted nothrow
    {
        inspector = !inspector;
    }

    /// Run queued UI-thread callbacks. Returns how many ran.
    size_t drain() @trusted
    {
        void delegate()[] items;
        synchronized (lock)
        {
            items = queue;
            queue = null;
        }
        foreach (dg; items)
        {
            try
                dg();
            catch (Exception e)
                logWarning("Headless UI task failed: " ~ e.msg);
        }
        return items.length;
    }
}

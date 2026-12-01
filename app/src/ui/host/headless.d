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

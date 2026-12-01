/// Open URLs, folders, and detached programs without console windows.
module modules.infra.os_open;

import std.process : spawnProcess, Config;
import modules.infra.logging : logWarning;

version (Windows) pragma(lib, "shell32");

/// Open `url` (or a file/folder path) with the user's default handler.
void openUrlInBrowser(string url) nothrow
{
    if (!url.length)
        return;
    try
    {
        version (Windows)
        {
            import core.sys.windows.windows : ShellExecuteW, SW_SHOWNORMAL;
            import std.utf : toUTF16z;

            ShellExecuteW(null, "open"w.ptr, url.toUTF16z, null, null, SW_SHOWNORMAL);
        }
        else version (OSX)
            spawnProcess(["open", url], null, Config.detached | Config.suppressConsole);
        else
            spawnProcess(["xdg-open", url], null, Config.detached | Config.suppressConsole);
    }
    catch (Exception e)
    {
        logWarning("Could not open " ~ url ~ ": " ~ e.msg);
    }
}

/// Open a folder or file in the shell (Explorer / Finder / xdg-open).
void openPath(string path) nothrow
{
    openUrlInBrowser(path);
}

/// Start a GUI program detached from this process (no console window).
bool launchDetached(string[] argv, string workDir = null) nothrow
{
    try
    {
        spawnProcess(argv, null, Config.detached | Config.suppressConsole, workDir);
        return true;
    }
    catch (Exception e)
    {
        logWarning("Launch failed: " ~ e.msg);
        return false;
    }
}

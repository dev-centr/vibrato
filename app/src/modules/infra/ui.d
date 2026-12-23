module modules.infra.ui;

import std.process : spawnProcess, Config;

void openUrlInBrowser(string url) @trusted
{
    if (!url.length)
        return;
    try
    {
        version (Windows)
            spawnProcess(["cmd", "/c", "start", "", url], null, Config.detached | Config.suppressConsole);
        else version (OSX)
            spawnProcess(["open", url], null, Config.detached);
        else
            spawnProcess(["xdg-open", url], null, Config.detached);
    }
    catch (Exception)
    {
    }
}
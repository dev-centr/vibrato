module modules.infra.uniconfig_launch;

import std.file : exists;
import std.path : buildPath;
import std.process : Config, environment, execute, spawnProcess;
import std.string : splitLines, strip;

/// Locate the installed UniConfig Config Panel executable.
string findUniConfigExe() @trusted
{
    version (Windows)
    {
        auto localApp = environment.get("LOCALAPPDATA", "");
        if (localApp.length)
        {
            auto p = buildPath(localApp, "Programs", "UniConfig Config Panel", "uniconfig.exe");
            if (exists(p))
                return p;
        }
    }
    try
    {
        version (Windows)
            auto r = execute(["where", "uniconfig"], null, Config.suppressConsole);
        else
            auto r = execute(["which", "uniconfig"], null, Config.suppressConsole);
        if (r.status == 0)
        {
            foreach (line; r.output.splitLines)
            {
                auto cand = line.strip;
                if (cand.length && exists(cand))
                    return cand;
            }
        }
    }
    catch (Exception)
    {
    }
    version (Windows)
    {
        enum devFallback = `Z:\code\github.com\dev-centr\uniconfig\uniconfig.exe`;
        if (exists(devFallback))
            return devFallback;
    }
    return "";
}

bool openUniConfigHome() @trusted
{
    auto exe = findUniConfigExe();
    if (!exe.length)
        return false;
    try
    {
        spawnProcess([exe], null, Config.suppressConsole | Config.detached);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

bool openWithUniConfig(string path) @trusted
{
    auto exe = findUniConfigExe();
    if (!exists(path) || !exe.length)
        return false;
    try
    {
        spawnProcess([exe, path], null, Config.suppressConsole | Config.detached);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

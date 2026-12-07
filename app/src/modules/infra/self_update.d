/**
 * Release update check (GitHub Releases for dev-centr/vibrato) and
 * per-user self-install into %LOCALAPPDATA%\Programs\Vibrato.
 *
 * All network and shell work runs in child processes with
 * `Config.suppressConsole` so no console window ever appears.
 */
module modules.infra.self_update;

import std.algorithm : startsWith, endsWith, canFind;
import std.array : split;
import std.conv : to;
import std.file : exists, mkdirRecurse, copy, thisExePath, tempDir, dirEntries, SpanMode, isFile;
import std.json : parseJSON, JSONType, JSONValue;
import std.path : buildPath, buildNormalizedPath, dirName, baseName;
import std.process : environment, execute, Config;
import std.string : strip, toLower;

import modules.infra.logging : logInfo, logWarning;

/// Version of this build (last released tag; bump with each release).
/// Release CI overwrites vibrato-version.txt from the tag before building,
/// so the update check compares against the real build version.
enum vibratoVersion = () {
    import std.string : strip;

    return import("vibrato-version.txt").strip;
}();

alias devcentrVersion = vibratoVersion;

enum releasesApiUrl = "https://api.github.com/repos/dev-centr/vibrato/releases/latest";
enum releasesPageUrl = "https://github.com/dev-centr/vibrato/releases";

struct ReleaseCheck
{
    bool ok;
    string error;
    string latestTag;
    string releaseUrl;
    /// Windows setup asset (…setup.exe), when published.
    string setupUrl;
    string setupName;
    bool newer;
}

/// Compare dotted numeric versions (leading `v` and pre-release suffix ignored).
int compareVersions(string a, string b) @safe pure
{
    static uint[] parts(string v) @safe pure
    {
        if (v.startsWith("v") || v.startsWith("V"))
            v = v[1 .. $];
        foreach (i, ch; v)
            if (ch == '-' || ch == '+')
            {
                v = v[0 .. i];
                break;
            }
        uint[] r;
        foreach (p; v.split("."))
        {
            uint n;
            foreach (ch; p)
            {
                if (ch < '0' || ch > '9')
                    break;
                n = n * 10 + (ch - '0');
            }
            r ~= n;
        }
        return r;
    }

    auto pa = parts(a), pb = parts(b);
    const n = pa.length > pb.length ? pa.length : pb.length;
    foreach (i; 0 .. n)
    {
        const x = i < pa.length ? pa[i] : 0;
        const y = i < pb.length ? pb[i] : 0;
        if (x != y)
            return x < y ? -1 : 1;
    }
    return 0;
}

unittest
{
    assert(compareVersions("v0.1.3", "0.1.2") > 0);
    assert(compareVersions("0.1.2", "v0.1.2") == 0);
    assert(compareVersions("0.1.10", "0.1.9") > 0);
    assert(compareVersions("0.2.0-dev", "0.1.9") > 0);
}

/// Query GitHub Releases (blocking; call from a background thread).
ReleaseCheck checkForUpdate(string currentVersion = vibratoVersion)
{
    ReleaseCheck r;
    try
    {
        auto res = execute(["curl", "-sSL", "--max-time", "20",
            "-H", "Accept: application/vnd.github+json",
            "-H", "User-Agent: DevCentr-Vibrato-update-check",
            releasesApiUrl], null, Config.suppressConsole);
        if (res.status != 0)
        {
            r.error = "curl exited with " ~ to!string(res.status) ~ ": " ~ res.output.strip;
            return r;
        }
        auto j = parseJSON(res.output);
        if (j.type != JSONType.object || "tag_name" !in j)
        {
            r.error = ("message" in j) ? j["message"].str : "Unexpected GitHub response.";
            return r;
        }
        r.latestTag = j["tag_name"].str;
        r.releaseUrl = ("html_url" in j) ? j["html_url"].str : releasesPageUrl;
        if ("assets" in j && j["assets"].type == JSONType.array)
        {
            foreach (a; j["assets"].array)
            {
                const name = a["name"].str;
                if (name.toLower.endsWith("setup.exe") && name.toLower.canFind("windows"))
                {
                    r.setupName = name;
                    r.setupUrl = a["browser_download_url"].str;
                    break;
                }
            }
        }
        r.newer = compareVersions(r.latestTag, currentVersion) > 0;
        r.ok = true;
        logInfo("Update check: latest " ~ r.latestTag ~ ", running " ~ currentVersion);
    }
    catch (Exception e)
    {
        r.error = e.msg;
        logWarning("Update check failed: " ~ e.msg);
    }
    return r;
}

/// Download the setup asset to %TEMP% (blocking). Returns local path or "" on failure.
string downloadSetup(ReleaseCheck rc, out string err)
{
    if (!rc.setupUrl.length)
    {
        err = "This release has no Windows setup asset.";
        return "";
    }
    auto dest = buildPath(tempDir(), rc.setupName.length ? rc.setupName : "Vibrato-setup.exe");
    try
    {
        auto res = execute(["curl", "-sSL", "--max-time", "600", "-o", dest, rc.setupUrl],
            null, Config.suppressConsole);
        if (res.status != 0 || !exists(dest))
        {
            err = "Download failed: " ~ res.output.strip;
            return "";
        }
    }
    catch (Exception e)
    {
        err = e.msg;
        return "";
    }
    return dest;
}

/// Per-user install directory: %LOCALAPPDATA%\Programs\Vibrato.
string installDir()
{
    auto la = environment.get("LOCALAPPDATA");
    if (!la.length)
        la = buildPath(environment.get("USERPROFILE", "."), "AppData", "Local");
    return buildPath(la, "Programs", "Vibrato");
}

/// True when this executable already runs from the per-user install directory.
bool runningFromInstallDir()
{
    version (Windows)
    {
        try
            return dirName(thisExePath()).toLower.strip("\\") == installDir().toLower.strip("\\");
        catch (Exception)
            return false;
    }
    else
        return true; // install button is Windows-only
}

/// Files copied by "Install Vibrato" (anything that exists beside the exe).
/// Files that ship next to Vibrato.exe: [installed name, path in a dev checkout relative to app/].
/// Keep in sync with scripts/package-windows.ps1 and packaging/windows/Vibrato.nsi.
immutable string[2][] installFiles = [
    ["Vibrato.exe", "Vibrato.exe"],
    ["helpersd.exe", "helpersd.exe"],
    ["vibrato.ico", "assets/icons/vibrato.ico"],
    ["LICENSE", "../LICENSE"],
    ["fallback-tools.json", "src/modules/cli_tools/fallback-tools.json"],
    ["fallback-advisor.sdl", "src/modules/toolchain_advisor/fallback-advisor.sdl"],
    ["fallback-advisor.json", "src/modules/toolchain_advisor/fallback-advisor.json"],
    ["distro-guide.sdl", "src/modules/wsl_manager/distro-guide.sdl"],
    ["content-types.sdl", "src/modules/content_create/content-types.sdl"],
    ["ai_stack_domain_pack.sdl", "src/modules/services/ai_stack_domain_pack.sdl"],
    ["agent_shell_registry.sdl", "src/modules/services/agent_shell_registry.sdl"],
];

/// Copy Vibrato into the per-user install dir and add a Start Menu shortcut.
/// Works from a packaged payload (data beside the exe) and from a dev checkout
/// (app/Vibrato.exe with data under app/src/modules). Returns the installed exe
/// path, or "" with `err` set.
string installSelf(out string err)
{
    version (Windows)
    {
        try
        {
            const src = dirName(thisExePath());
            const dst = installDir();
            mkdirRecurse(dst);
            foreach (f; installFiles)
            {
                foreach (cand; [buildPath(src, f[0]), buildNormalizedPath(src, f[1])])
                {
                    if (exists(cand))
                    {
                        copy(cand, buildPath(dst, f[0]));
                        break;
                    }
                }
            }
            foreach (langs; [buildPath(src, "languages"), buildPath(src, "src", "modules", "languages")])
            {
                if (!exists(langs))
                    continue;
                mkdirRecurse(buildPath(dst, "languages"));
                foreach (e; dirEntries(langs, "*.sdl", SpanMode.shallow))
                    if (e.isFile)
                        copy(e.name, buildPath(dst, "languages", baseName(e.name)));
                break;
            }
            const exe = buildPath(dst, "Vibrato.exe");
            if (!exists(exe))
            {
                err = "Vibrato.exe was not copied to " ~ dst;
                return "";
            }
            createStartMenuShortcut(exe, err);
            logInfo("Installed DevCentr Vibrato to " ~ dst);
            return exe;
        }
        catch (Exception e)
        {
            err = e.msg;
            logWarning("Install failed: " ~ e.msg);
            return "";
        }
    }
    else
    {
        err = "Install is only available on Windows.";
        return "";
    }
}

/// Create %APPDATA%\Microsoft\Windows\Start Menu\Programs\DevCentr Vibrato\DevCentr Vibrato.lnk.
bool createStartMenuShortcut(string exe, out string err)
{
    version (Windows)
    {
        auto appData = environment.get("APPDATA");
        if (!appData.length)
        {
            err = "APPDATA is not set.";
            return false;
        }
        auto dir = buildPath(appData, "Microsoft", "Windows", "Start Menu", "Programs", "DevCentr Vibrato");
        mkdirRecurse(dir);
        auto lnk = buildPath(dir, "DevCentr Vibrato.lnk");
        string ps = "$s=(New-Object -ComObject WScript.Shell).CreateShortcut('" ~ psQuote(lnk) ~ "');"
            ~ "$s.TargetPath='" ~ psQuote(exe) ~ "';"
            ~ "$s.WorkingDirectory='" ~ psQuote(dirName(exe)) ~ "';"
            ~ "$s.IconLocation='" ~ psQuote(exe) ~ ",0';$s.Save()";
        auto res = execute(["powershell", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden",
            "-Command", ps], null, Config.suppressConsole);
        if (res.status != 0)
        {
            err = "Shortcut creation failed: " ~ res.output.strip;
            return false;
        }
        return true;
    }
    else
    {
        err = "Shortcuts are Windows-only.";
        return false;
    }
}

private string psQuote(string s) @safe pure
{
    string o;
    foreach (ch; s)
    {
        if (ch == '\'')
            o ~= "''";
        else
            o ~= ch;
    }
    return o;
}

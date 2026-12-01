module modules.services.context7_submit_dialog;

import context7.submit;
import dui;
import ui.kit;
import ui.context;
import ui.modal;
import modules.infra.logging : logInfo, logWarning;
import std.algorithm : endsWith, startsWith;
import std.process : environment, execute, Config;
import std.string : indexOf, strip;

/// Ask for a documentation URL and send it to the Context7 index.
private final class Context7SubmitModal : Modal
{
    State!string url;
    State!string websiteBase;
    State!string apiKey;
    string status;
    bool busy;

    this(string repoRoot)
    {
        super("Submit docs to Context7");
        apiKey = environment.get("CONTEXT7_API_KEY", "");
        string origin;
        runAsync("git-origin", () { origin = originHttps(repoRoot); }, (string err) {
            if (!url.value.length)
                url = origin;
        });
    }

    private void submit()
    {
        auto u = url.value.strip;
        auto base = websiteBase.value.strip;
        auto key = apiKey.value.strip;
        if (u.length == 0)
        {
            status = "A source URL is required.";
            uiRebuild();
            return;
        }
        if (key.length == 0)
        {
            status = "Set CONTEXT7_API_KEY or type a key. It is not saved.";
            uiRebuild();
            return;
        }
        status = "Submitting…";
        busy = true;
        SubmitOptions options;
        if (base.length)
            options.websiteBaseUrl = base;
        SubmitResult result;
        runAsync("context7-submit", () { result = submitSource(SubmitRequest(u, null, options, key)); }, (string err) {
            busy = false;
            if (err.length)
            {
                logWarning("Context7 submit failed: " ~ err);
                status = err;
            }
            else if (result.ok)
            {
                auto line = result.message;
                if (result.libraryName.length)
                    line ~= " " ~ result.libraryName;
                logInfo("Context7 submit: " ~ line);
                status = line;
            }
            else
            {
                logWarning("Context7 submit: " ~ result.message);
                status = result.message;
            }
        });
        uiRebuild();
    }

    override Widget[] actions() @trusted
    {
        return [PrimaryBtn(busy ? "Submitting…" : "Submit", () @trusted { submit(); }, busy)];
    }

    override Widget build() @trusted
    {
        Widget[] k = [
            Para("This sends a source URL to the Context7 index. It does not install anything on this machine.\n"
                ~ "For a website, set the HTML documentation root. That root is often not the page the homepage links to.",
                LabelStyle.secondary),
            formRow("Source URL", Field(&url, "https://github.com/org/repo")),
            formRow("Website documentation root (optional)", Field(&websiteBase)),
            formRow("Context7 API key", Field(&apiKey, "CONTEXT7_API_KEY")),
            Row(PrimaryBtn(busy ? "Submitting…" : "Submit", () @trusted { submit(); }, busy),
                Btn("Close", () @trusted { closeModal(this); })),
        ];
        if (status.length)
            k ~= Alert("Context7", status, AlertVariant.info);
        return LongCol(k, 10);
    }
}

void showContext7SubmitDialog(string repoRoot)
{
    logInfo("Opening Context7 submit for " ~ repoRoot);
    pushModal(new Context7SubmitModal(repoRoot));
}

private string originHttps(string repoRoot)
{
    if (repoRoot.length == 0)
        return "";
    auto res = execute(["git", "-C", repoRoot, "remote", "get-url", "origin"], null, Config.suppressConsole);
    if (res.status != 0)
        return "";
    return httpsRemote(res.output.strip);
}

private string httpsRemote(string raw)
{
    auto s = raw.strip;
    if (s.endsWith(".git"))
        s = s[0 .. $ - 4];
    if (s.startsWith("https://") || s.startsWith("http://"))
        return s;
    if (s.startsWith("git@"))
    {
        auto colon = s.indexOf(":");
        if (colon > 4)
            return "https://" ~ s[4 .. colon] ~ "/" ~ s[colon + 1 .. $];
    }
    if (s.startsWith("ssh://git@"))
    {
        auto rest = s["ssh://git@".length .. $];
        auto slash = rest.indexOf("/");
        if (slash > 0)
            return "https://" ~ rest;
    }
    return s;
}

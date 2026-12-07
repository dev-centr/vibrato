module modules.repo_tools.repo_terminal_widget;

import dui;
import ui.kit;
import ui.context;
import modules.appearance.settings : AppearanceSettings, appearanceDataRoot, loadAppearanceSettings,
    saveAppearanceSettings;
import modules.infra.logging : logInfo, logError;
import modules.repo_tools.env_refresh;
import modules.repo_tools.registry;
import std.conv : to;
import std.datetime : Clock;
import std.process : pipeProcess, Redirect, Config, wait, spawnProcess;
import std.string : strip;
import core.sync.mutex : Mutex;
import core.thread : Thread;

private class TerminalCommandState
{
    private Mutex _mutex;
    private string _output;
    private bool _completed;
    private int _exitCode = int.min;
    private size_t _version;

    this()
    {
        _mutex = new Mutex();
    }

    void appendLine(string line)
    {
        synchronized (_mutex)
        {
            _output ~= line ~ "\n";
            _version++;
        }
    }

    void markComplete(int exitCode)
    {
        synchronized (_mutex)
        {
            _completed = true;
            _exitCode = exitCode;
            _version++;
        }
    }

    void snapshot(out string output, out bool completed, out int exitCode, out size_t changeVersion)
    {
        synchronized (_mutex)
        {
            output = _output.dup;
            completed = _completed;
            exitCode = _exitCode;
            changeVersion = _version;
        }
    }
}

private final class CommandEntry
{
    TerminalCommandState state;
    string command;
    string output;
    size_t lastVersion;
    bool completed;
    int exitCode = int.min;
}

/// Integrated repo terminal: command blocks with captured output, env-drift light,
/// env refresh helper, and an external terminal launcher.
final class RepoTerminalWidget
{
    private string repoRoot;
    private RepoToolsRegistry repoTools;
    private CommandEntry[] entries;
    private State!string input;
    private string status;
    private EnvRefreshPlan plan;
    private bool planReady;
    private bool hostAvailable;
    private bool envDrift;
    private string baseline;
    private bool fingerprintBusy;
    private int ticks;
    private bool autoRun;

    this(string repoRoot, RepoToolsRegistry repoTools)
    {
        this.repoRoot = repoRoot;
        this.repoTools = repoTools;
        autoRun = uiSettings().envRefreshAutoRun;
        registerSelf();
        refreshPlan();
        checkEnvDrift();
    }

    private AppearanceSettings uiSettings()
    {
        return loadAppearanceSettings(appearanceDataRoot());
    }

    private void registerSelf()
    {
        ToolInstance inst;
        inst.id = "integrated-terminal-" ~ repoRoot;
        inst.repoRoot = repoRoot;
        inst.kind = ToolKind.builtinModule;
        inst.label = "Integrated Terminal";
        inst.icon = "terminal";
        inst.pid = 0;
        inst.executable = "";
        inst.startedAt = Clock.currTime;
        inst.lastSeenAliveAt = Clock.currTime;
        repoTools.registerOrUpdateInstance(inst);
    }

    /// Resolve the env-refresh plan (probes PATH) in the background.
    private void refreshPlan()
    {
        const pref = uiSettings().terminalShell;
        EnvRefreshPlan p;
        bool host;
        runAsync("env-refresh-plan", () {
            p = planEnvRefresh(pref);
            host = shellHostOnPath();
        }, (string err) {
            plan = p;
            hostAvailable = host;
            planReady = true;
        });
    }

    private void checkEnvDrift()
    {
        if (fingerprintBusy)
            return;
        fingerprintBusy = true;
        string fp;
        runAsync("env-fingerprint", () { fp = osEnvFingerprint(); }, (string err) {
            fingerprintBusy = false;
            if (err.length)
                return;
            if (baseline.length == 0)
            {
                baseline = fp;
                return;
            }
            const drifted = fp != baseline;
            if (drifted != envDrift)
            {
                envDrift = drifted;
                if (drifted)
                    refreshPlan();
            }
        });
    }

    /// Called by the host every ~500 ms. Returns true when the UI should rebuild.
    bool tick()
    {
        ticks++;
        if (ticks % 6 == 0) // ~3 s, like the old timer
            checkEnvDrift();
        bool changed;
        foreach (e; entries)
        {
            string output;
            bool completed;
            int exitCode;
            size_t v;
            e.state.snapshot(output, completed, exitCode, v);
            if (v != e.lastVersion)
            {
                e.lastVersion = v;
                e.output = output;
                e.completed = completed;
                e.exitCode = exitCode;
                changed = true;
            }
        }
        if (changed)
            uiRebuild();
        return changed;
    }

    private void onRefreshEnvClicked()
    {
        if (!planReady)
        {
            status = "Still resolving the env refresh recipe…";
            return;
        }
        input = plan.command;
        if (autoRun)
            runCurrentCommand();
        // After a refresh intent, re-baseline so the light returns to green.
        baseline = null;
        envDrift = false;
        checkEnvDrift();
    }

    private void runCurrentCommand()
    {
        string command = input.value.strip();
        if (command.length == 0)
            return;
        logInfo("Repo terminal run: " ~ command);
        auto entry = new CommandEntry();
        entry.state = new TerminalCommandState();
        entry.command = command;
        entries ~= entry;
        input = "";

        auto root = repoRoot;
        auto threadState = entry.state;
        auto shell = resolveTerminalShell(uiSettings().terminalShell);
        auto worker = new Thread({
            int exitCode = 1;
            try
            {
                auto args = shellInvokeArgs(shell, command);
                // stderr merged into stdout so a chatty stderr can never fill its pipe and block.
                auto pipes = pipeProcess(args, Redirect.stdin | Redirect.stdout | Redirect.stderrToStdout,
                    null, Config.suppressConsole, root);
                pipes.stdin.close();
                foreach (line; pipes.stdout.byLine())
                    threadState.appendLine(line.idup);
                exitCode = wait(pipes.pid);
            }
            catch (Exception e)
            {
                threadState.appendLine("Error: " ~ e.msg);
                logError("Repo terminal command failed to start: " ~ e.msg);
            }
            threadState.markComplete(exitCode);
        });
        worker.isDaemon = true;
        worker.start();
        resetScroll("terminal-blocks");
        setScrollOffset("terminal-blocks", 1e9);
    }

    private void openExternalTerminal()
    {
        auto args = externalTerminalArgs(repoRoot, uiSettings().terminalShell);
        try
        {
            spawnProcess(args, null, Config.suppressConsole | Config.detached);
            logInfo("Opened external terminal: " ~ args.to!string);
        }
        catch (Exception e)
        {
            logError("Open external terminal failed: " ~ e.msg);
            status = "Open external terminal failed: " ~ e.msg;
        }
    }

    private static string suffix(bool completed, int exitCode)
    {
        if (!completed)
            return "running";
        return exitCode == 0 ? "done" : "failed " ~ to!string(exitCode);
    }

    Widget build() @trusted
    {
        const mode = autoRun ? "inject+run" : "preview";
        Widget[] chrome = [
            Row(Badge(envDrift ? "● drift" : "● in sync", envDrift ? BadgeVariant.destructive : BadgeVariant.secondary),
                Label(envDrift ? "PATH / system env changed — refresh this session?" : "Env in sync with OS store snapshot")),
            Label(planReady ? "[" ~ plan.shellLabel ~ "] " ~ plan.command ~ "  (" ~ plan.sourceNote ~ ", " ~ mode ~ ")"
                : "Resolving env refresh recipe…", LabelStyle.caption).wrap(true),
            Row(Btn("Refresh Env", () @trusted { onRefreshEnvClicked(); }, envDrift ? ButtonVariant.accent : ButtonVariant.secondary),
                Toggle("Auto-run (no Enter)", autoRun, (bool on) @trusted {
                    autoRun = on;
                    auto s = uiSettings();
                    s.envRefreshAutoRun = on;
                    saveAppearanceSettings(appearanceDataRoot(), s);
                    uiRebuild();
                })),
        ];

        Widget[] blocks;
        foreach (i, e; entries)
        {
            const role = !e.completed ? SurfaceRole.alertInfo : e.exitCode == 0 ? SurfaceRole.muted : SurfaceRole.alertDestructive;
            blocks ~= hintSurface(VStack(
                Row(Label(e.command, LabelStyle.headline), Badge(suffix(e.completed, e.exitCode),
                    !e.completed ? BadgeVariant.accent : e.exitCode == 0 ? BadgeVariant.secondary : BadgeVariant.destructive)),
                CodeBlock(e.output.length ? e.output : (e.completed ? "(no output)" : "…"), 300))
                .spacing(6).padding(8).alignItems(AlignItems.Stretch), role, true, 6);
        }
        if (!blocks.length)
            blocks ~= Muted("Run a command in " ~ repoRoot ~ ". Output is captured here; history is kept across env refresh.");

        Widget[] index = [Label("Commands", LabelStyle.headline)];
        foreach (i, e; entries)
        {
            string label = e.command;
            if (label.length > 36)
                label = label[0 .. 33] ~ "...";
            index ~= Label(to!string(i + 1) ~ ". " ~ label, LabelStyle.caption);
        }

        auto toolbar = Row(Field(&input, "command…", () @trusted { runCurrentCommand(); }).flexGrow(1).width(0),
            PrimaryBtn("Run", () @trusted { runCurrentCommand(); }),
            Btn("Clear", () @trusted { input = ""; uiRebuild(); }, ButtonVariant.plain),
            Btn("Clear History", () @trusted { entries = null; uiRebuild(); }, ButtonVariant.plain, entries.length == 0),
            Btn("Open External Terminal", () @trusted { openExternalTerminal(); uiRebuild(); }))
            .width(Length.percent(100));

        auto blocksBox = ScrollBox("terminal-blocks", 360, LongCol(blocks, 6));
        Widget body_ = contentWidth() >= 820
            ? HStack(VStack(LongCol(index, 2)).width(200).alignItems(AlignItems.Stretch),
                VStack(blocksBox).flexGrow(1).alignItems(AlignItems.Stretch)).spacing(10).alignItems(AlignItems.Start)
                .width(Length.percent(100))
            : blocksBox;
        Widget[] k = [Card(Col(chrome).spacing(6)), body_, toolbar];
        k ~= Label("Session shell: " ~ (planReady ? plan.shellLabel : "…") ~ ". External: "
            ~ (hostAvailable ? "shell-host available" : "built-in external terminal")
            ~ (status.length ? ". " ~ status : ". History is kept across env refresh."), LabelStyle.caption);
        return Col(k).spacing(8);
    }
}

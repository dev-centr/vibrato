/**
 * DevCentr desktop shell (dui/dew).
 *
 * Startup is split so the window appears immediately: heavy work (definition
 * sync, tool probes, repo scans) runs on background threads after the window
 * is shown, and every failure is logged to ~/.dev-center/logs/dev-center.log.
 */
module app;

import dui;

import ui.context;
import ui.icons;
import ui.kit;
import ui.modal;

import modules.template_installer.installer;
import modules.template_installer.project_manager;
import modules.repo_tools.registry;
import modules.repo_tools.git_diff_stats;
import modules.repo_tools.repo_browser;
import modules.repo_tools.git_gui_dialog : showGitGuiSelectorDialog;
import modules.repo_tools.hallmark_toolbar : createRepoToolbar;
import modules.repo_tools.repo_terminal_widget : RepoTerminalWidget;
import modules.project_recognizer.recognizer;
import modules.project_recognizer.profiles_dir;
import modules.system_overview.tool_manager;
import modules.system_overview.widgets : ToolStatusDashboard;
import modules.workflow_templates_store.browser;
import modules.workflow_templates_store.store;
import modules.infra.discovery : discoverInfra, InfraDiscoveryMode, InfraDiscoverySummary;
import modules.infra.logging : initDevCenterLogging, logInfo, logWarning, logError, currentLogPath;
import modules.infra.ui : InfraDiscoveryPanel, openUrlInBrowser;
import modules.infra.self_update;
import modules.infra.os_open : launchDetached;
import modules.infra.console_attach : attachParentConsoleIfAny;
import modules.toolchain_advisor.ui : ToolchainAdvisorPanel;
import modules.toolchain_advisor.cache : ToolchainAdvisorCache;
import modules.toolchain_advisor.settings : loadAdvisorSettings;
import modules.toolchain_advisor.settings_dialog : showAdvisorSettingsDialog;
import modules.wsl_manager.ui : WslManagerPanel;
import modules.wsl_manager.guide_loader : loadDistroGuideFromSdl, bundledGuideSdlPath;
import modules.ecosystems.loader : loadEcosystemFromSdl, bundledLanguageSdlPath;
import modules.ecosystems.ui : EcosystemManagerPanel, controlPlaneAdvisory;
import modules.ecosystems.model : defaultTcpDocsUrl, EcosystemDefinition;
import modules.cli_tools.ui : CliToolsCatalogPanel;
import modules.cli_tools.cache : CliToolsCatalogCache;
import modules.cli_tools.settings : loadCliToolsSettings, CliToolsSettings;
import modules.cli_tools.catalog : loadCliToolsCatalogFromJson;
import modules.cli_tools.context : detectHostContext, contextLabel;
import modules.cli_tools.model : CliToolsCatalog;
import modules.control_plane.tasks_panel : TasksPanel;
import modules.services.ai_config_dialog : showAIConfigDialog;
import modules.rules_editor.panel : RulesEditorPanel, ExtensionsStorePanel;
import modules.helpers.panel : HelpersStatusPanel;
import modules.helpers.tripwire : warnIfDamagedHelperBlocksAction;
import modules.services.context7_submit_dialog : showContext7SubmitDialog;
import modules.appearance.settings_dialog : showAppearanceSettingsDialog;
import modules.content_create.ui : showCreateContentMenu;
import modules.content_create.model : CreateContentOptions;
import modules.content_create.launch : LaunchArgs, parseLaunchArgs, runSpecializedMode, specializedModeTitle;
import modules.vcs.vcs_profiles : loadProfilesJson, getProviderForHost, hasOrgProfileSupport, orgProfilePublicUrl,
    orgProfileMemberUrl, orgProfilePublicRepoUrl, orgProfilePrivateRepoUrl, VCSProviderProfile;

import std.json : JSONValue;
import std.path;
import std.file;
import std.conv;
import std.process : environment;
import std.algorithm : endsWith, canFind;
import std.array : empty, array;
import std.string : toLower, strip;

version (Windows)
    import ui.host.win32;

/// Sidebar sections, in order.
enum Page : size_t
{
    home,
    browse,
    project,
    tools,
    workflows,
    infra,
    install,
    advisor,
    wsl,
    flutter,
    tasks,
    rules,
    extensions,
    helpers,
}

immutable string[] pageLabels = [
    "Home", "Browse Projects", "Project Analysis", "Tool Status", "Workflow templates", "Infra",
    "Install or add", "Stack Advisor", "WSL", "Flutter", "Task list", "Rules", "Extensions", "Helpers",
];

/// Background job state for a lazily loaded page section.
enum Load : ubyte
{
    idle,
    loading,
    ready,
    failed,
}

class DevCenterApp
{
    DuiApp app;
    version (Windows) Win32Host host;
    bool standalone; /// specialized create modes: quit when the last modal closes

    TemplateInstaller installer;
    ProjectWorkspaceManager projectManager;
    ToolManager toolManager;
    ToolchainAdvisorCache toolchainCache;
    CliToolsCatalogCache cliToolsCache;
    CliToolsSettings cliToolsSettings;
    CliToolsCatalog cliToolsCatalog;
    string cliToolsFallbackJsonPath;
    string dataRootPath;
    string toolchainFallbackPath;
    RepoToolsRegistry repoTools;
    ArchitectureModel currentModel;
    string codeRoot;
    JSONValue vcsProfiles;

    string lastBuildError; /// message of the last failed root build (self-test)

    // Navigation / theme
    size_t page = Page.home;
    bool darkOverride;      /// user toggled away from the OS theme
    bool isDark;

    // Startup + update state
    string startupError;
    Load toolsLoad, advisorLoad, reposLoad, workflowsLoad, infraLoad, projectLoad;
    string toolsError, advisorError, reposError, workflowsError, infraError;
    ReleaseCheck update;
    bool updateChecking;
    string updateStatus;
    bool installed;

    // Browse projects
    RepoNode[] allRepos;
    DiffStats[string] diffStats;
    State!string repoQuery;
    string selectedRepoPath;
    string selectedHost;
    string selectedOwner;
    size_t repoTab;
    RepoTerminalWidget terminal;
    string terminalRepo;

    // Pages
    ToolStatusDashboard toolDashboard;
    CliToolsCatalogPanel cliCatalogPanel;
    size_t toolsTab;
    ToolchainAdvisorPanel advisorPanel;
    WslManagerPanel wslPanel;
    EcosystemManagerPanel flutterPanel;
    EcosystemDefinition flutterDef;
    TasksPanel tasksPanel;
    RulesEditorPanel rulesEditorPanel;
    ExtensionsStorePanel extensionsStorePanel;
    HelpersStatusPanel helpersPanel;
    size_t helpersAttention;
    WorkflowTemplateRef[] workflowTemplateList;
    size_t selectedWorkflow = size_t.max;
    InfraDiscoveryPanel infraPanel;
    string pendingOpenPath;
    bool pendingOpenHelpers;
    string pendingHelperId;

    this()
    {
        dataRootPath = buildPath(getHomeDir(), ".dev-center");
        installer = new TemplateInstaller(buildPath(dataRootPath, "templates"));
        toolManager = new ToolManager();
        repoTools = new RepoToolsRegistry(dataRootPath);
        auto advisorSettings = loadAdvisorSettings(dataRootPath);
        toolchainCache = new ToolchainAdvisorCache(buildPath(dataRootPath, "toolchain-advisor"),
            advisorSettings.definitionsRepoUrl);
        toolchainFallbackPath = ToolchainAdvisorPanel.bundledFallbackSdlPath();
        cliToolsSettings = loadCliToolsSettings(dataRootPath);
        cliToolsCache = new CliToolsCatalogCache(buildPath(dataRootPath, "equivalence-rules-cli"),
            cliToolsSettings.definitionsRepoUrl);
        cliToolsFallbackJsonPath = CliToolsCatalogPanel.bundledFallbackJsonPath();

        string drive = environment.get("CODE_ROOT");
        if (drive is null || drive.length == 0)
        {
            version (Windows)
                codeRoot = "Z:\\code";
            else
                codeRoot = buildPath(getHomeDir(), "code");
        }
        else
            codeRoot = drive;

        string projectRoot = getcwd();
        string profilesDir = findProjectMapStacksDir();
        ViewOptions recogOpts;
        recogOpts.cacheRoot = buildPath(".dev-center", "cache", "recognizer");
        recogOpts.includeInactiveFiles = true;
        recogOpts.includeStacks = true;
        recogOpts.includeRoles = false;
        ProjectRecognizer recognizer;
        if (profilesDir.length && exists(profilesDir))
            recognizer = ProjectRecognizer.fromProfilesDir(profilesDir, recogOpts);
        else
            recognizer = new ProjectRecognizer([RecognitionRule("Generic", "General project", "", [], [], [], [], [])], recogOpts);
        projectManager = new ProjectWorkspaceManager(projectRoot, recognizer);

        try
            vcsProfiles = loadProfilesJson(buildPath(projectRoot, "src", "modules", "vcs", "profiles.json5"));
        catch (Exception e)
            logWarning("VCS profiles not loaded: " ~ e.msg);
        installed = runningFromInstallDir();
        logInfo("DevCenterApp constructed (no network or probes yet).");
    }

    // ------------------------------------------------------------------
    // Startup
    // ------------------------------------------------------------------

    /// Kick off background work once the window is visible.
    void startBackgroundWork()
    {
        reloadCliToolsCatalogAsync(false);
        syncAdvisorAsync(false, false);
        checkForUpdatesAsync(false);
        helpersPanel = new HelpersStatusPanel((size_t n) { helpersAttention = n; uiRebuild(); });
        helpersPanel.refresh();
        if (pendingOpenHelpers)
        {
            showPage(Page.helpers);
            if (pendingHelperId.length)
                helpersPanel.focusHelper(pendingHelperId);
        }
        else if (pendingOpenPath.length)
        {
            selectedRepoPath = pendingOpenPath;
            showPage(Page.browse);
        }
    }

    void reloadCliToolsCatalogAsync(bool forceSync)
    {
        if (toolsLoad == Load.loading)
            return;
        toolsLoad = Load.loading;
        CliToolsCatalog cat;
        auto mgr = new ToolManager();
        runAsync("cli-tools-catalog", () {
            cliToolsCache.updateCache(forceSync);
            string jsonPath = cliToolsCache.resolveCatalogJsonPath(cliToolsFallbackJsonPath);
            cat = loadCliToolsCatalogFromJson(jsonPath);
            mgr.refresh(&cat);
        }, (string err) {
            if (err.length)
            {
                toolsLoad = Load.failed;
                toolsError = err;
                return;
            }
            cliToolsCatalog = cat;
            toolManager = mgr;
            toolDashboard = null;
            cliCatalogPanel = null;
            toolsLoad = Load.ready;
        });
    }

    void syncAdvisorAsync(bool forceful, bool reportFailure)
    {
        if (advisorLoad == Load.loading)
            return;
        advisorLoad = Load.loading;
        auto cache = toolchainCache;
        bool ok;
        typeof(ToolchainAdvisorPanel.loadCatalog("", "")) catalog;
        runAsync("advisor-definitions", () {
            ok = cache.updateCache(forceful);
            string sdlPath = cache.resolveCatalogSdlPath(toolchainFallbackPath);
            string jsonPath = cache.resolveCatalogJsonPath(ToolchainAdvisorPanel.bundledFallbackJsonPath());
            catalog = ToolchainAdvisorPanel.loadCatalog(sdlPath, jsonPath);
        }, (string err) {
            if (err.length)
            {
                advisorLoad = Load.failed;
                advisorError = err;
                return;
            }
            advisorPanel = new ToolchainAdvisorPanel(catalog);
            advisorLoad = Load.ready;
            if (!ok && reportFailure)
                uiMessage("Stack Advisor",
                    "Could not sync definitions from Git. Using bundled fallback. Check network and git.");
        });
    }

    void checkForUpdatesAsync(bool manual)
    {
        if (updateChecking)
            return;
        updateChecking = true;
        updateStatus = "Checking for updates…";
        ReleaseCheck rc;
        runAsync("update-check", () { rc = checkForUpdate(); }, (string err) {
            updateChecking = false;
            update = rc;
            if (!rc.ok)
            {
                updateStatus = "Update check failed";
                if (manual)
                    uiMessage("Check for Updates", "Could not reach GitHub Releases.\n\n" ~ rc.error);
                return;
            }
            if (updatesDisabledByPolicy() && rc.error.length)
                updateStatus = rc.error;
            else
                updateStatus = rc.newer ? "Update available: " ~ rc.latestTag : "Up to date (" ~ vibratoVersion ~ ")";
            if (manual && !rc.newer)
                uiMessage("Check for Updates", "DevCentr Vibrato " ~ vibratoVersion ~ " is the latest release.");
            else if (rc.newer)
                offerUpdate();
        });
        // Template cache refresh used to live on this button; keep it for manual checks.
        if (manual)
            runAsync("template-cache", () { installer.updateCache(true); });
    }

    void offerUpdate()
    {
        if (!update.newer)
            return;
        if (updatesDisabledByPolicy())
        {
            uiMessage("Updates disabled", "VIBRATO_UPDATE_POLICY (or UpdatePolicy) is set to disabled.");
            return;
        }
        if (update.channel == InstallChannel.winget)
        {
            if (uiConfirm("Update available", "DevCentr Vibrato " ~ update.latestTag
                    ~ " is available (running " ~ vibratoVersion
                    ~ ").\n\nThis install is managed by WinGet. Run winget upgrade now?"))
            {
                updateStatus = "Starting winget upgrade…";
                if (launchDetached(["winget", "upgrade", "-e", "--id", wingetPackageId, "--disable-interactivity"]))
                    uiMessage("Update", "WinGet upgrade started. Vibrato may close when the new package installs.");
                else
                    uiMessage("Update", "Could not start winget. Try:\nwinget upgrade -e --id DevCentr.Vibrato");
            }
            return;
        }
        if (!update.setupUrl.length)
        {
            if (uiConfirm("Update available", "DevCentr Vibrato " ~ update.latestTag
                    ~ " is available. Open the release page?"))
                openUrlInBrowser(update.releaseUrl);
            return;
        }
        if (!uiConfirm("Update available", "DevCentr Vibrato " ~ update.latestTag
                ~ " is available (running " ~ vibratoVersion
                ~ ").\n\nDownload, verify, and run the installer now?\nVibrato will quit so the installer can replace its files."))
            return;
        updateStatus = "Downloading " ~ update.setupName ~ "…";
        string path, err;
        auto rc = update;
        runAsync("update-download", () { path = downloadSetup(rc, err); }, (string e) {
            if (!path.length)
            {
                updateStatus = "Download failed";
                uiMessage("Update", "Download failed: " ~ (err.length ? err : e));
                return;
            }
            if (launchDetached([path]))
            {
                updateStatus = "Installer started";
                uiMessage("Update", "The DevCentr Vibrato installer has started. Vibrato will close now so the installer can replace its files.");
                version (Windows)
                {
                    import core.sys.windows.windows : PostMessageW, WM_CLOSE;

                    PostMessageW(host.hwnd, WM_CLOSE, 0, 0);
                }
            }
            else
            {
                updateStatus = "Could not start installer";
                uiMessage("Update", "Could not start the installer. It was saved to:\n" ~ path);
            }
        });
    }

    void showAboutDialog()
    {
        import modules.infra.logging : currentLogPath;

        string channelLabel(InstallChannel c)
        {
            final switch (c)
            {
            case InstallChannel.direct:
                return "direct / NSIS";
            case InstallChannel.winget:
                return "winget";
            case InstallChannel.portable:
                return "portable / dev";
            case InstallChannel.unknown:
                return "unknown";
            }
        }

        const ch = update.ok ? update.channel : detectInstallChannel();
        string body = "DevCentr Vibrato " ~ vibratoVersion
            ~ "\nChannel: " ~ channelLabel(ch)
            ~ "\nUpdate status: " ~ (updateStatus.length ? updateStatus : "not checked yet")
            ~ "\n\nDocs: https://docs.devcentr.org"
            ~ "\nReleases: " ~ releasesPageUrl
            ~ "\nLog: " ~ currentLogPath();
        uiMessage("About DevCentr Vibrato", body);
    }

    void openHelp()
    {
        openUrlInBrowser("https://docs.devcentr.org");
    }

    void openLogFolder()
    {
        import modules.infra.logging : currentLogPath;
        import modules.infra.os_open : openPath;
        import std.path : dirName;

        auto p = currentLogPath();
        if (p.length)
            openPath(dirName(p));
        else
            uiMessage("Logs", "No log file yet.");
    }

    void reportIssue()
    {
        openUrlInBrowser("https://github.com/dev-centr/vibrato/issues/new");
    }

    void installSelfInteractive()
    {
        if (!uiConfirm("Install DevCentr Vibrato", "Install DevCentr Vibrato for this user?\n\nFiles are copied to:\n"
                ~ installDir() ~ "\n\nand a Start Menu shortcut is added."))
            return;
        string err, exe;
        runAsync("install-self", () { exe = installSelf(err); }, (string e) {
            if (!exe.length)
            {
                uiMessage("Install DevCentr Vibrato", "Install failed: " ~ (err.length ? err : e));
                return;
            }
            installed = true;
            auto msg = "DevCentr Vibrato is installed at:\n" ~ exe;
            if (err.length)
                msg ~= "\n\nNote: " ~ err;
            if (uiConfirm("Install DevCentr Vibrato", msg ~ "\n\nLaunch the installed copy now?"))
                launchDetached([exe], dirName(exe));
        });
    }

    // ------------------------------------------------------------------
    // Navigation
    // ------------------------------------------------------------------

    void showPage(size_t index)
    {
        logInfo("Switching to page " ~ (index < pageLabels.length ? pageLabels[index] : to!string(index)));
        page = index;
        final switch (cast(Page) index)
        {
        case Page.home:
            break;
        case Page.browse:
            if (reposLoad == Load.idle)
                refreshReposAsync();
            break;
        case Page.project:
            refreshProjectAsync();
            break;
        case Page.tools:
            if (toolsLoad == Load.idle || toolsLoad == Load.failed)
                reloadCliToolsCatalogAsync(false);
            break;
        case Page.workflows:
            if (workflowsLoad != Load.loading)
                refreshWorkflowsAsync();
            break;
        case Page.infra:
            if (infraLoad != Load.loading)
                refreshInfraAsync();
            break;
        case Page.install:
            warnIfDamagedHelperBlocksAction("installing tools or technologies", ["explorer-path-fix"],
                () { showPage(Page.helpers); });
            break;
        case Page.advisor:
            if (advisorLoad == Load.idle || advisorLoad == Load.failed)
                syncAdvisorAsync(false, false);
            break;
        case Page.wsl:
            if (wslPanel is null)
                wslPanel = new WslManagerPanel(loadDistroGuideFromSdl(bundledGuideSdlPath()));
            wslPanel.refresh();
            break;
        case Page.flutter:
            mountFlutter();
            break;
        case Page.tasks:
            if (tasksPanel is null)
                tasksPanel = new TasksPanel();
            tasksPanel.start();
            break;
        case Page.rules:
            if (rulesEditorPanel is null)
                rulesEditorPanel = new RulesEditorPanel(buildPath(dataRootPath, "extensions", "catalog.json"), codeRoot);
            else
                rulesEditorPanel.reload();
            break;
        case Page.extensions:
            if (extensionsStorePanel is null)
                extensionsStorePanel = new ExtensionsStorePanel(buildPath(dataRootPath, "extensions", "catalog.json"));
            else
                extensionsStorePanel.refresh();
            break;
        case Page.helpers:
            if (helpersPanel is null)
                helpersPanel = new HelpersStatusPanel((size_t n) { helpersAttention = n; uiRebuild(); });
            else
                helpersPanel.refresh();
            break;
        }
        resetScroll("page");
        uiRebuild();
    }

    string flutterError;

    void mountFlutter()
    {
        try
        {
            flutterDef = loadEcosystemFromSdl(bundledLanguageSdlPath("flutter"), "flutter");
            flutterPanel = new EcosystemManagerPanel(flutterDef, defaultTcpDocsUrl,
                "https://docs.devcentr.org/general-knowledge/latest/how-to/flutter-setup.html");
            flutterError = null;
        }
        catch (Exception e)
        {
            flutterPanel = null;
            flutterError = e.msg;
            logError("Flutter ecosystem definition failed to load: " ~ e.msg);
        }
    }

    void tick()
    {
        if (tasksPanel !is null && page == Page.tasks)
            tasksPanel.tick();
        if (terminal !is null && page == Page.browse)
            terminal.tick();
        if (auto m = topModal())
            if (m.tick())
                uiRebuild();
    }

    // ------------------------------------------------------------------
    // Data refresh (background)
    // ------------------------------------------------------------------

    void refreshReposAsync()
    {
        reposLoad = Load.loading;
        RepoNode[] repos;
        DiffStats[string] stats;
        const root = codeRoot;
        runAsync("repo-scan", () {
            repos = scanCodeRoot(root);
            foreach (r; repos)
                stats[r.fullPath] = computeDiffStats(r.fullPath);
        }, (string err) {
            if (err.length)
            {
                reposLoad = Load.failed;
                reposError = err;
                return;
            }
            allRepos = repos;
            diffStats = stats;
            reposLoad = Load.ready;
        });
    }

    void refreshProjectAsync()
    {
        projectLoad = Load.loading;
        ArchitectureModel model;
        auto pm = projectManager;
        runAsync("project-analysis", () { model = pm.identifyStacks(); }, (string err) {
            projectLoad = err.length ? Load.failed : Load.ready;
            if (!err.length)
                currentModel = model;
        });
    }

    void refreshWorkflowsAsync()
    {
        workflowsLoad = Load.loading;
        WorkflowTemplateRef[] list;
        runAsync("workflow-templates", () { list = fetchTemplatesList(getWorkflowTemplatesStoreURL()); }, (string err) {
            if (err.length)
            {
                workflowsLoad = Load.failed;
                workflowsError = err;
                return;
            }
            workflowTemplateList = list;
            selectedWorkflow = size_t.max;
            workflowsLoad = Load.ready;
        });
    }

    void refreshInfraAsync()
    {
        infraLoad = Load.loading;
        InfraDiscoverySummary summary;
        string scopeRoot = getcwd();
        runAsync("infra-discovery", () {
            summary = discoverInfra(scopeRoot, InfraDiscoveryMode.IntegratedPerRepo, scopeRoot);
        }, (string err) {
            if (err.length)
            {
                infraLoad = Load.failed;
                infraError = err;
                return;
            }
            infraPanel = new InfraDiscoveryPanel(summary);
            infraLoad = Load.ready;
        });
    }

    // ------------------------------------------------------------------
    // Root build
    // ------------------------------------------------------------------

    Widget buildRoot(ref UiBuilder ui) @trusted
    {
        try
        {
            auto w = buildRootUnsafe();
            lastBuildError = null;
            return w;
        }
        catch (Throwable e)
        {
            lastBuildError = e.msg;
            logError("UI build failed: " ~ e.msg ~ "\n" ~ e.info.toString());
            beginKitBuild(app.theme.current, uiViewportWidth() - modalHorizontalInsetPx);
            return VStack(
                Label("DevCentr Vibrato hit an error while drawing this screen.", LabelStyle.title2),
                Muted(e.msg),
                Muted("Details are in " ~ currentLogPath()),
                Row(PrimaryBtn("Go Home", () @trusted { page = Page.home; uiRebuild(); }))
            ).spacing(12).padding(pagePaddingPx).width(Length.percent(100)).height(Length.percent(100));
        }
    }

    private Widget buildRootUnsafe()
    {
        const vw = uiViewportWidth();
        if (auto m = topModal())
        {
            beginKitBuild(app.theme.current, vw - modalHorizontalInsetPx);
            return buildModal(m);
        }
        if (standalone)
        {
            version (Windows)
                uiPost(() @trusted {
                    import core.sys.windows.windows : PostMessageW, WM_CLOSE;

                    PostMessageW(host.hwnd, WM_CLOSE, 0, 0);
                });
            beginKitBuild(app.theme.current, vw - modalHorizontalInsetPx);
            return VStack(Label("Closing…")).padding(pagePaddingPx).width(Length.percent(100)).height(Length.percent(100));
        }
        const sidebarW = page == Page.home ? 0f : sidebarWidthPx;
        // gContentWidth is the inner scroll column after chrome, sidebar, and page padding.
        beginKitBuild(app.theme.current, vw - sidebarW - chromeHorizontalInsetPx - 2f * pagePaddingPx);

        Widget[] main;
        if (startupError.length)
            main ~= Alert("Startup problem", startupError, AlertVariant.destructive);
        if (update.newer)
            main ~= hintSurface(HStack(
                Label("DevCentr Vibrato " ~ update.latestTag ~ " is available (you have " ~ vibratoVersion ~ ").", LabelStyle.headline),
                Spacer(),
                PrimaryBtn("Update…", () @trusted { offerUpdate(); }),
                Btn("Release notes", () @trusted { openUrlInBrowser(update.releaseUrl); })
            ).spacing(8).padding(10).alignItems(AlignItems.Center).width(Length.percent(100)),
                SurfaceRole.alertInfo, true);
        main ~= ScrollArea_("page", VStack(buildPage()).padding(pagePaddingPx).spacing(16)
            .alignItems(AlignItems.Stretch).width(Length.percent(100)));

        auto content = VStack(main).spacing(0).flexGrow(1).alignItems(AlignItems.Stretch);
        Widget body;
        if (page == Page.home)
            body = HStack(content).flexGrow(1).alignItems(AlignItems.Stretch).width(Length.percent(100));
        else
            body = HStack(buildSidebar(sidebarW), Separator(true), content)
                .flexGrow(1).alignItems(AlignItems.Stretch).width(Length.percent(100));

        return VStack(buildTopBar(), Separator(), body, Separator(), buildStatusBar())
            .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    }

    private Widget buildTopBar()
    {
        Widget[] kids = [Label("DevCentr Vibrato", LabelStyle.title3), Spacer()];
        if (update.newer)
            kids ~= Badge("Update " ~ update.latestTag, BadgeVariant.accent);
        version (Windows)
        {
            if (!installed)
                kids ~= StyledButton("Install Vibrato", ButtonVariant.accent, () @trusted { installSelfInteractive(); });
        }
        kids ~= Btn("Home", () @trusted { showPage(Page.home); }, ButtonVariant.plain);
        kids ~= Btn("AI Config", () @trusted { showAIConfigDialog(selectedRepoPath); }, ButtonVariant.plain);
        kids ~= Btn("Tasks", () @trusted { showPage(Page.tasks); }, ButtonVariant.plain);
        kids ~= Btn("Appearance", () @trusted { showAppearanceSettingsDialog(dataRootPath); }, ButtonVariant.plain);
        kids ~= Btn(updateChecking ? "Checking…" : "Check for Updates", () @trusted { checkForUpdatesAsync(true); },
            ButtonVariant.bordered, updateChecking);
        kids ~= Btn("Help", () @trusted { openHelp(); }, ButtonVariant.plain);
        kids ~= Btn("About", () @trusted { showAboutDialog(); }, ButtonVariant.plain);
        kids ~= Btn("Logs", () @trusted { openLogFolder(); }, ButtonVariant.plain);
        kids ~= Btn("Report issue", () @trusted { reportIssue(); }, ButtonVariant.plain);
        kids ~= themedIconButton(isDark ? ChromeIcon.sun : ChromeIcon.moon, () @trusted { toggleTheme(); });
        return hintSurface(HStack(kids).spacing(6).padding(8).height(topBarHeightPx).alignItems(AlignItems.Center)
            .width(Length.percent(100)), SurfaceRole.toolbar);
    }

    private Widget buildSidebar(float w)
    {
        Widget[] items;
        foreach (i, label; pageLabels)
        {
            const idx = i;
            string text = label;
            if (i == Page.helpers && helpersAttention > 0)
                text = "Helpers (" ~ to!string(helpersAttention) ~ ")";
            items ~= sidebarNavRow(i, text, page == i, () @trusted { showPage(idx); });
        }
        return hintSurface(VStack(items).spacing(2).padding(8).width(w).alignItems(AlignItems.Stretch),
            SurfaceRole.sidebar);
    }

    private Widget buildStatusBar()
    {
        string left = "Code root: " ~ codeRoot ~ "   ·   cwd: " ~ getcwd();
        string right = updateStatus.length ? updateStatus : "DevCentr Vibrato " ~ vibratoVersion;
        return hintSurface(HStack(Label(left, LabelStyle.tertiary), Spacer(), Label(right, LabelStyle.tertiary))
            .padding(6).height(statusBarHeightPx).alignItems(AlignItems.Center).width(Length.percent(100)), SurfaceRole.toolbar);
    }

    private Widget buildModal(Modal m)
    {
        Widget[] bar = [Label(m.title, LabelStyle.title3), Spacer()];
        bar ~= m.actions();
        bar ~= Btn("Close", () @trusted { closeModal(); });
        auto header = hintSurface(HStack(bar).spacing(6).padding(8).height(topBarHeightPx).alignItems(AlignItems.Center)
            .width(Length.percent(100)), SurfaceRole.toolbar);
        return VStack(header, Separator(),
            ScrollArea_("modal:" ~ m.title, VStack(m.build()).padding(pagePaddingPx).spacing(12)
                .alignItems(AlignItems.Stretch).width(Length.percent(100))))
            .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    }

    void toggleTheme()
    {
        darkOverride = true;
        applyTheme(!isDark, true);
    }

    void applyTheme(bool dark, bool animate)
    {
        isDark = dark;
        if (animate)
            app.theme.setMode(dark ? ThemeMode.dark : ThemeMode.light);
        else
            app.theme.reset(dark ? ThemeMode.dark : ThemeMode.light);
        version (Windows)
            if (host !is null)
                host.themeChanged(dark);
        uiRebuild();
    }

    // ------------------------------------------------------------------
    // Pages
    // ------------------------------------------------------------------

    private Widget buildPage()
    {
        final switch (cast(Page) page)
        {
        case Page.home:
            return buildHome();
        case Page.browse:
            return buildBrowse();
        case Page.project:
            return buildProject();
        case Page.tools:
            return buildTools();
        case Page.workflows:
            return buildWorkflows();
        case Page.infra:
            return buildInfra();
        case Page.install:
            return buildInstall();
        case Page.advisor:
            return buildAdvisor();
        case Page.wsl:
            return Col(PageHeader("WSL",
                "Instance management lives here (list, default, guidance). WSL Settings is complementary—shared VM options like memory and networking."),
                Row(Btn("Refresh", () @trusted { wslPanel.refresh(); })),
                wslPanel !is null ? wslPanel.build() : Muted("Loading…")).spacing(12);
        case Page.flutter:
            return buildFlutter();
        case Page.tasks:
            return Col(PageHeader("Task list"), tasksPanel !is null ? tasksPanel.build() : Muted("Loading…"));
        case Page.rules:
            if (rulesEditorPanel !is null)
                rulesEditorPanel.setRepo(selectedRepoPath);
            return rulesEditorPanel !is null ? rulesEditorPanel.build() : Muted("Loading…");
        case Page.extensions:
            return extensionsStorePanel !is null ? extensionsStorePanel.build() : Muted("Loading…");
        case Page.helpers:
            return helpersPanel !is null ? helpersPanel.build() : Muted("Loading…");
        }
    }

    private Widget loadingOr(Load l, string err, lazy Widget ready, string what)
    {
        final switch (l)
        {
        case Load.idle:
        case Load.loading:
            return Row(Label("Loading " ~ what ~ "…", LabelStyle.secondary));
        case Load.failed:
            return Alert("Could not load " ~ what, err.length ? err : "See the log for details.", AlertVariant.warning);
        case Load.ready:
            return ready;
        }
    }

    private Widget homeCard(string title, string body, string action, size_t target)
    {
        return InfoCard(title, body, PrimaryBtn(action, () @trusted { showPage(target); }));
    }

    private Widget buildHome()
    {
        auto w = contentWidth();
        // Two cards per row when wide enough.
        Widget[] cards = [
            homeCard("Browse Projects", "Explore templates, discover local projects, and manage your workspace.", "Open Browser", Page.browse),
            homeCard("Tool Status", "Overview of installed development tools, PATH variables, and available missing tools.", "View Dashboard", Page.tools),
            homeCard("Workflow templates", "Browse full workflow files to copy. Not GitHub Marketplace actions — real templates.", "Open store", Page.workflows),
            homeCard("Install or add", "Add Infrastructure as Code (OpenTofu) or project technologies (frameworks, runtimes) to this repo.", "Install or add…", Page.install),
            homeCard("Stack Advisor", "Choose host OS, target platform, and toolchain—WSL vs MinGW vs MSVC and cross-build paths explained.", "Open advisor", Page.advisor),
            homeCard("WSL", "List distros, set the default, read which Linux to pick, and open Windows WSL Settings.", "Manage WSL", Page.wsl),
            homeCard("Flutter", "Ecosystem management: community version bridges, control-plane advisory, and docs.", "Manage Flutter", Page.flutter),
            homeCard("Rules", "Templates installed on this computer, and the rule layers for the open repository. Layers can be read with no repository selected.", "Open the rules editor", Page.rules),
        ];
        Widget[] rows;
        if (w >= 760)
        {
            for (size_t i = 0; i < cards.length; i += 2)
            {
                auto a = VStack(cards[i]).flexGrow(1).alignItems(AlignItems.Stretch);
                auto b = i + 1 < cards.length ? VStack(cards[i + 1]).flexGrow(1).alignItems(AlignItems.Stretch) : Spacer().flexGrow(1);
                rows ~= HStack(a, b).spacing(16).alignItems(AlignItems.Stretch).width(Length.percent(100));
            }
        }
        else
            rows = cards;
        return Col(PageHeader("Welcome to DevCentr Vibrato", "Pick an area to start. Everything is also in the sidebar."),
            VStack(rows).spacing(16).alignItems(AlignItems.Stretch).width(Length.percent(100))).spacing(20);
    }

    // --- Browse Projects --------------------------------------------------

    private Widget buildBrowse()
    {
        Widget[] header = [
            PageHeader("Browse Projects", "Repositories under " ~ codeRoot ~ ", grouped by host and owner."),
            WideRow(VStack(Field(&repoQuery, "Search repositories…")).flexGrow(1).alignItems(AlignItems.Stretch),
                Btn("Refresh", () @trusted { refreshReposAsync(); }),
                Btn("Open Git Viewer", () @trusted {
                    if (selectedRepoPath.length)
                        showGitGuiSelectorDialog(selectedRepoPath, repoTools);
                    else
                        uiMessage("Git Viewer", "Select a repository first.");
                }),
                Btn("Discover Tools", () @trusted {
                    string[] roots;
                    foreach (r; allRepos)
                        roots ~= r.fullPath;
                    auto reg = repoTools;
                    runAsync("discover-tools", () { reg.discoverExternalTools(roots); });
                })),
        ];
        auto listW = contentWidth() >= masterDetailBreakpointPx ? 380f : contentWidth();
        auto list = loadingOr(reposLoad, reposError, buildRepoList(listW), "repositories");
        auto details = buildRepoDetails();
        Widget body;
        if (contentWidth() >= masterDetailBreakpointPx)
            body = HStack(
                VStack(ScrollBox("repos", 560, list)).width(listW).alignItems(AlignItems.Stretch),
                VStack(details).flexGrow(1).alignItems(AlignItems.Stretch).spacing(12)
            ).spacing(masterDetailGapPx).alignItems(AlignItems.Start).width(Length.percent(100));
        else
            body = Col(ScrollBox("repos", 360, list), details);
        return Col(header ~ [body]).spacing(12);
    }

    private Widget buildRepoList(float width)
    {
        auto filtered = filterRepos(allRepos, repoQuery.value);
        if (!filtered.length)
            return Muted(allRepos.length ? "No repositories match the search." : "No repositories found under " ~ codeRoot ~ ".");
        Widget[] rows;
        string lastHost, lastOwner;
        foreach (repo; filtered)
        {
            if (repo.host != lastHost)
            {
                rows ~= Label(repo.host, LabelStyle.headline);
                lastHost = repo.host;
                lastOwner = "";
            }
            if (repo.owner != lastOwner)
            {
                const h = repo.host, o = repo.owner;
                rows ~= TextRow((repo.isClone ? "  .clones/" : "  ") ~ repo.owner,
                    selectedRepoPath.length == 0 && selectedOwner == o && selectedHost == h,
                    () @trusted { selectedHost = h; selectedOwner = o; selectedRepoPath = ""; uiRebuild(); },
                    LabelStyle.secondary);
                lastOwner = repo.owner;
            }
            string label = (repo.isFork ? "    ⑂ " : "    ") ~ repo.name;
            if (auto s = repo.fullPath in diffStats)
            {
                if (s.isDirty)
                    label ~= "  [+" ~ to!string(s.linesAdded) ~ " / -" ~ to!string(s.linesRemoved)
                        ~ " (" ~ to!string(s.filesChanged) ~ " files)]";
                else
                    label ~= "  (clean)";
            }
            auto tools = repoTools.instancesForRepo(repo.fullPath);
            if (tools.length)
                label ~= "  🔧" ~ to!string(tools.length);
            const r = repo;
            rows ~= TextRow(label, selectedRepoPath == repo.fullPath, () @trusted {
                selectedHost = r.host;
                selectedOwner = r.owner;
                selectedRepoPath = r.fullPath;
                repoTab = 0;
                uiRebuild();
            });
        }
        return LongCol(rows, 2);
    }

    private Widget buildRepoDetails()
    {
        Widget[] kids;
        if (selectedRepoPath.length)
            kids ~= createRepoToolbar(selectedRepoPath, installer, repoTools);
        if (selectedOwner.length && selectedHost.length && !selectedRepoPath.length)
            kids ~= buildOrgProfile();
        if (selectedRepoPath.length)
        {
            static immutable const(char)[][] tabs = ["Overview", "Terminal"];
            kids ~= Chips(cast(const(char)[][]) tabs, repoTab, (size_t i) @trusted { repoTab = i; uiRebuild(); });
            if (repoTab == 0)
            {
                const detailWrap = wrapBesideList(380f);
                kids ~= Card(
                    Label("Repository Details", LabelStyle.title3),
                    Para("Repository: " ~ selectedRepoPath, LabelStyle.secondary, detailWrap),
                    Actions(Act("Open AI Config", () @trusted { showAIConfigDialog(selectedRepoPath); }),
                        Act("Open Context7 Skills Browser", () @trusted { openUrlInBrowser("https://context7.com/skills/"); }),
                        Act("Submit docs to Context7", () @trusted { showContext7SubmitDialog(selectedRepoPath); }),
                        Act("New file / project…", () @trusted {
                            CreateContentOptions opts;
                            opts.repoPath = selectedRepoPath;
                            showCreateContentMenu(opts);
                        })),
                    Muted("Use the Terminal tab for repo-scoped commands. Use AI Config for Context7 MCP and skills. Submit docs to Context7 sends a source URL to the index.",
                        detailWrap));
            }
            else
            {
                if (terminal is null || terminalRepo != selectedRepoPath)
                {
                    terminal = new RepoTerminalWidget(selectedRepoPath, repoTools);
                    terminalRepo = selectedRepoPath;
                }
                kids ~= terminal.build();
            }
        }
        else if (!(selectedOwner.length && selectedHost.length))
            kids ~= Muted("Select a repository or organization to view details.");

        // Attached tools
        Widget[] toolRows = [Label("Attached Tools", LabelStyle.headline)];
        if (!selectedRepoPath.length)
            toolRows ~= Muted(selectedOwner.length ? "Select a repo under this org to see attached tools." : "Select a repo to see tools");
        else
        {
            auto tools = repoTools.instancesForRepo(selectedRepoPath);
            if (!tools.length)
                toolRows ~= Muted("No tools attached");
            foreach (t; tools)
            {
                const pid = t.pid;
                toolRows ~= TextRow(t.label ~ " (PID " ~ to!string(t.pid) ~ ")", false, () @trusted {
                    import modules.repo_tools.platform : bringProcessToFront;

                    bringProcessToFront(pid);
                });
            }
        }
        kids ~= Card(toolRows);
        return Col(kids).spacing(12);
    }

    private Widget buildOrgProfile()
    {
        auto profile = getProviderForHost(vcsProfiles, selectedHost);
        if (!hasOrgProfileSupport(profile))
            return InfoCard("Organization: " ~ selectedHost ~ "/" ~ selectedOwner, "This host has no organization profile support.");
        string infoText = "Provider: " ~ profile.displayName ~ " — Profile READMEs in " ~ profile.orgProfile.publicRepo;
        if (profile.orgProfile.privateRepo.length > 0)
            infoText ~= " / " ~ profile.orgProfile.privateRepo;
        const owner = selectedOwner;
        Act[] acts = [
            Act("Open Public Profile", () @trusted { openUrlInBrowser(orgProfilePublicUrl(profile, owner)); }),
            Act("Open Private Profile", () @trusted { openUrlInBrowser(orgProfileMemberUrl(profile, owner)); }),
            Act("Open Public Profile Repo", () @trusted { openUrlInBrowser(orgProfilePublicRepoUrl(profile, owner)); }),
        ];
        if (profile.orgProfile.privateRepo.length)
            acts ~= Act("Open Private Profile Repo", () @trusted { openUrlInBrowser(orgProfilePrivateRepoUrl(profile, owner)); });
        acts ~= Act("Highlight Profile Repos in Tree", () @trusted { highlightProfileRepos(profile); });
        return Card(Label("Organization Profile", LabelStyle.title3), Muted(infoText), Actions(acts));
    }

    void highlightProfileRepos(VCSProviderProfile profile)
    {
        string publicPath = buildPath(codeRoot, selectedHost, selectedOwner, profile.orgProfile.publicRepo);
        string privatePath = profile.orgProfile.privateRepo.length > 0
            ? buildPath(codeRoot, selectedHost, selectedOwner, profile.orgProfile.privateRepo) : "";
        foreach (r; allRepos)
        {
            if (r.host == selectedHost && r.owner == selectedOwner
                && (r.fullPath == publicPath || (privatePath.length && r.fullPath == privatePath)))
            {
                selectedRepoPath = r.fullPath;
                uiRebuild();
                return;
            }
        }
        uiMessage("Profile Repos", "No local copy of profile repos found. Clone " ~ profile.orgProfile.publicRepo
            ~ " or " ~ profile.orgProfile.privateRepo ~ " first.");
    }

    // --- Project Analysis -------------------------------------------------------

    private Widget buildProject()
    {
        Widget[] rows;
        foreach (s; currentModel.techStacks)
            rows ~= Card(Label(s.name, LabelStyle.headline), Muted(s.description));
        if (projectLoad == Load.ready && !rows.length)
            rows ~= Muted("No stacks recognized in this folder.");
        return Col(PageHeader("Project Analysis", "Path: " ~ getcwd()),
            Row(Btn("Re-analyze", () @trusted { refreshProjectAsync(); })),
            projectLoad == Load.loading ? Muted("Analyzing…") : LongCol(rows, 8)).spacing(12);
    }

    // --- Tool Status ----------------------------------------------------------------

    private Widget buildTools()
    {
        string ctxText = "CLI install profiles from dev-centr/equivalence-rules-cli. Installs run interactively and are logged to ~/.dev-center/install-audit/.";
        if (toolsLoad == Load.ready)
        {
            string ctx = detectHostContext(cliToolsCatalog, cliToolsSettings.preferImmutable);
            ctxText = "Host: " ~ contextLabel(cliToolsCatalog, ctx) ~ " | Profiles: dev-centr/equivalence-rules-cli | "
                ~ to!string(cliToolsCatalog.tools.length) ~ " tools | Audit: ~/.dev-center/install-audit/";
            if (toolDashboard is null)
                toolDashboard = new ToolStatusDashboard(toolManager, true, () { showPage(Page.helpers); });
            if (cliCatalogPanel is null)
                cliCatalogPanel = new CliToolsCatalogPanel(cliToolsCatalog, ctx, cliToolsSettings.preferImmutable,
                    dataRootPath, () { reloadCliToolsCatalogAsync(false); });
        }
        static immutable const(char)[][] tabs = ["Installed", "Catalog"];
        Widget body = loadingOr(toolsLoad, toolsError,
            toolsTab == 0 ? toolDashboard.build() : cliCatalogPanel.build(), "tool status (probing installed tools)");
        return Col(PageHeader("Tool Status Overview", ctxText),
            WideRow(Chips(cast(const(char)[][]) tabs, toolsTab, (size_t i) @trusted { toolsTab = i; uiRebuild(); }),
                Spacer(), Btn("Refresh catalog", () @trusted { reloadCliToolsCatalogAsync(true); }, ButtonVariant.secondary,
                    toolsLoad == Load.loading)),
            body).spacing(12);
    }

    // --- Workflow templates ---------------------------------------------------------

    private Widget buildWorkflows()
    {
        Widget[] rows;
        foreach (i, t; workflowTemplateList)
        {
            const idx = i;
            rows ~= TextRow(t.name ~ " (" ~ t.source ~ ")", selectedWorkflow == i,
                () @trusted { selectedWorkflow = idx; uiRebuild(); });
        }
        if (workflowsLoad == Load.ready && !rows.length)
            rows ~= Muted("No templates found in the store.");
        return Col(PageHeader("Workflow templates", "Install into: " ~ getcwd()),
            Actions(Act("Refresh list", () @trusted { refreshWorkflowsAsync(); }),
                Act("Install into repo", () @trusted { installSelectedWorkflow(); }, ButtonVariant.accent),
                Act("Open store in browser", () @trusted { openWorkflowTemplatesStore(); })),
            loadingOr(workflowsLoad, workflowsError, LongCol(rows, 2), "workflow templates")).spacing(12);
    }

    void installSelectedWorkflow()
    {
        if (selectedWorkflow >= workflowTemplateList.length)
        {
            uiMessage("Install", "Select a template first.");
            return;
        }
        string baseUrl = getWorkflowTemplatesStoreURL();
        string id = workflowTemplateList[selectedWorkflow].id;
        auto content = fetchTemplateContent(baseUrl, id);
        if (!content)
        {
            uiMessage("Install", "Could not fetch template content.");
            return;
        }
        string errMsg;
        bool ok = installTemplateIntoRepo(getcwd(), content.filename, content.content, errMsg);
        if (ok)
            uiMessage("Install", "Installed " ~ content.filename ~ " into .github/workflows/");
        else
            uiMessage("Install failed", errMsg);
    }

    // --- Infra ----------------------------------------------------------------------

    private Widget buildInfra()
    {
        return Col(PageHeader("Infrastructure (IaC)", "Scope: " ~ getcwd()),
            Actions(Act("Refresh", () @trusted { refreshInfraAsync(); }),
                Act("Docs", () @trusted {
                    openUrlInBrowser("https://docs.devcentr.org/general-knowledge/latest/explanation/infrastructure/iac.html");
                })),
            loadingOr(infraLoad, infraError, infraPanel !is null ? infraPanel.build() : Muted(""), "infrastructure")).spacing(12);
    }

    // --- Install or add ---------------------------------------------------------------

    private Widget buildInstall()
    {
        return Col(PageHeader("Install or add", "Repo: " ~ getcwd()),
            InfoCard("Infrastructure as Code", "Bootstrap an OpenTofu root module in infra/ (main.tofu + variables.tofu).",
                PrimaryBtn("Add Infrastructure as Code (OpenTofu)", () @trusted { bootstrapOpenTofuHere(); }),
                Btn("Docs: Infrastructure as Code", () @trusted {
                    openUrlInBrowser("https://docs.devcentr.org/general-knowledge/latest/explanation/infrastructure/iac.html");
                })),
            InfoCard("Project technologies", "Frameworks and runtimes.",
                Btn("Add project technologies (frameworks, runtimes)", () @trusted {
                    uiMessage("Project technologies",
                        "Frameworks and runtimes will be available here. Use the sidebar to open Project Analysis or Infra.");
                }))).spacing(12);
    }

    void bootstrapOpenTofuHere()
    {
        string repo = getcwd();
        string infraDir = buildPath(repo, "infra");
        if (exists(infraDir) && isDir(infraDir))
        {
            uiMessage("Infra", "infra/ already exists. Use the Infra page to view it.");
            return;
        }
        mkdirRecurse(infraDir);
        string mainContent = `// OpenTofu root module. Add resources and modules here.
// See https://developer.opentofu.org/docs

resource "null_resource" "example" {
  triggers = {
    example = "bootstrap"
  }
}
`;
        string varsContent = `// Input variables for this OpenTofu configuration.

variable "example" {
  description = "Example variable"
  type        = string
  default     = "hello"
}
`;
        std.file.write(buildPath(infraDir, "main.tofu"), mainContent);
        std.file.write(buildPath(infraDir, "variables.tofu"), varsContent);
        uiMessage("Infra", "Created infra/ with main.tofu and variables.tofu. Open the Infra page to see it.");
    }

    // --- Stack Advisor ----------------------------------------------------------------

    private Widget buildAdvisor()
    {
        return Col(PageHeader("Stack Advisor",
            "Definitions sync from github.com/dev-centr/stack-advisor. Walk through each step; recommendations update as you select."),
            Actions(Act("Definitions source…", () @trusted {
                showAdvisorSettingsDialog(dataRootPath, toolchainCache.remoteUrl, (string url) {
                    toolchainCache = new ToolchainAdvisorCache(buildPath(dataRootPath, "toolchain-advisor"), url);
                    syncAdvisorAsync(true, true);
                });
            }), Act("Refresh definitions", () @trusted { syncAdvisorAsync(true, true); }, ButtonVariant.secondary,
                advisorLoad == Load.loading)),
            loadingOr(advisorLoad, advisorError, advisorPanel !is null ? advisorPanel.build() : Muted(""),
                "Stack Advisor definitions")).spacing(12);
    }

    // --- Flutter ------------------------------------------------------------------------

    private Widget buildFlutter()
    {
        if (flutterPanel is null && !flutterError.length)
            mountFlutter();
        Widget[] kids = [PageHeader("Flutter",
            "Ecosystem management for Flutter. Community version managers are a bridge until the official entrypoint owns pinning and repair."),
            Row(Btn("Refresh", () @trusted { mountFlutter(); uiRebuild(); }))];
        if (flutterPanel is null)
        {
            kids ~= Alert("Could not load the Flutter definition", flutterError, AlertVariant.destructive);
            return Col(kids).spacing(12);
        }
        auto advisory = controlPlaneAdvisory(flutterDef, defaultTcpDocsUrl);
        if (advisory.id.valid)
            kids ~= advisory;
        kids ~= flutterPanel.build();
        return Col(kids).spacing(12);
    }

    static string getHomeDir()
    {
        version (Windows)
        {
            // USERPROFILE is the real user profile (C:\Users\<name>).
            // HOMEDRIVE/HOMEPATH can point at a share/drive root (e.g. Z:\),
            // which would create a stray "Users/" tree relative to that root.
            string up = environment.get("USERPROFILE");
            if (up && up.length)
                return up;
            string la = environment.get("LOCALAPPDATA");
            if (la && la.length)
                return dirName(la);
            string drive = environment.get("HOMEDRIVE");
            string path = environment.get("HOMEPATH");
            if (drive && path)
                return buildPath(drive, path);
            return environment.get("HOME");
        }
        else
            return environment.get("HOME");
    }
}

/// Last-resort crash report when the UI cannot start.
private void reportFatal(string what, string detail) nothrow
{
    logError(what ~ ": " ~ detail);
    version (Windows)
    {
        try
        {
            import core.sys.windows.windows : MessageBoxW, MB_OK, MB_ICONERROR;
            import std.utf : toUTF16z;

            auto msg = what ~ "\n\n" ~ detail ~ "\n\nLog: " ~ currentLogPath();
            MessageBoxW(null, msg.toUTF16z, "DevCentr Vibrato"w.ptr, MB_OK | MB_ICONERROR);
        }
        catch (Exception)
        {
        }
    }
    else
    {
        import core.stdc.stdio : fprintf, stderr;

        try
            fprintf(stderr, "%.*s: %.*s\n", cast(int) what.length, what.ptr, cast(int) detail.length, detail.ptr);
        catch (Exception)
        {
        }
    }
}

int main(string[] args)
{
    attachParentConsoleIfAny();
    try
        initDevCenterLogging(buildPath(DevCenterApp.getHomeDir(), ".dev-center"));
    catch (Exception e)
    {
        // Logging is best-effort; keep going.
    }
    logInfo("DevCentr Vibrato " ~ vibratoVersion ~ " starting: " ~ to!string(args));

    try
        return runApp(args);
    catch (Throwable t)
    {
        reportFatal("DevCentr Vibrato failed to start", t.msg ~ "\n" ~ t.info.toString());
        return 1;
    }
}

private int runApp(string[] args)
{
    auto la = parseLaunchArgs(args);
    const specialized = la.mode == "new-file" || la.mode == "new-project" || la.mode == "new-installer"
        || la.mode == "emit-ci" || la.mode == "inplace-path";

    auto dc = new DevCenterApp();
    if (la.mode == "open" && la.path.length)
        dc.pendingOpenPath = la.path;
    if (la.mode == "helpers")
        dc.pendingOpenHelpers = true;
    foreach (a; args)
    {
        if (a == "--mode=helpers" || a == "vibrato://helpers" || a == "devcentr://helpers")
            dc.pendingOpenHelpers = true;
        else if (a.length > 9 && a[0 .. 9] == "--helper=")
        {
            dc.pendingOpenHelpers = true;
            dc.pendingHelperId = a[9 .. $];
        }
        else if (a.length > 18 && a[0 .. 18] == "vibrato://helpers/")
        {
            dc.pendingOpenHelpers = true;
            dc.pendingHelperId = a[18 .. $];
        }
        else if (a.length > 19 && a[0 .. 19] == "devcentr://helpers/")
        {
            dc.pendingOpenHelpers = true;
            dc.pendingHelperId = a[19 .. $];
        }
    }

    if (args.canFind("--version") || args.canFind("-V"))
    {
        import std.stdio : writeln;

        writeln("DevCentr Vibrato ", vibratoVersion);
        return 0;
    }
    if (args.canFind("--self-test"))
        return selfTest(dc);

    version (Windows)
    {
        dc.host = new Win32Host(&dc.app);
        setUiHost(dc.host);
        dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
        dc.isDark = systemPrefersDark();
        dc.app.theme.reset(dc.isDark ? ThemeMode.dark : ThemeMode.light);
        dc.host.onTick = () { dc.tick(); };
        dc.host.onSystemTheme = (bool dark) {
            // OS theme changed: drop any manual override and follow the OS again.
            dc.darkOverride = false;
            dc.applyTheme(dark, true);
        };
        dc.host.onKeyPre = (KeyEvent ev) {
            if (ev.key == "Escape" && topModal() !is null && !dc.standalone)
            {
                closeModal();
                return true;
            }
            if (ev.key == "F5")
            {
                dc.showPage(dc.page);
                return true;
            }
            return false;
        };
        const title = specialized ? specializedModeTitle(la) : "DevCentr Vibrato";
        if (!dc.host.create(title, specialized ? 760 : 1280, specialized ? 620 : 820))
        {
            reportFatal("DevCentr Vibrato could not create its window", "See the log for the Win32 error.");
            return 1;
        }
        dc.host.themeChanged(dc.isDark);
        if (specialized)
        {
            if (la.path.length == 0)
                la.path = getcwd();
            runSpecializedMode(la);
            dc.standalone = true;
        }
        dc.host.show();
        if (!specialized)
            dc.startBackgroundWork();
        return dc.host.run();
    }
    else
        return selfTest(dc);
}

/// Build every page and dialog without a window (`--self-test`, and the default on
/// non-Windows hosts). Background loads are pumped until they settle. Returns the
/// number of screens that failed to build (0 = pass).
private int selfTest(DevCenterApp dc)
{
    import core.thread : Thread;
    import core.time : Duration, msecs, MonoTime, seconds;
    import std.algorithm : sort;
    import std.stdio : writeln, stdout;
    import ui.host.headless : HeadlessHost;

    auto host = new HeadlessHost();
    setUiHost(host);
    setTextMeasure(&defaultTextMeasure);
    dc.app.init((ref UiBuilder ui) @trusted => dc.buildRoot(ui));
    dc.app.dew.resize(1280, 820);

    int failures;
    void render(string what)
    {
        dc.app.rebuild();
        fixIntrinsicSizes(dc.app.dew.ui.store, dc.app.dew.root);
        layoutTree(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.width, dc.app.dew.height);
        if (clampScrollAreas(dc.app.dew.ui.store))
            layoutTree(dc.app.dew.ui.store, dc.app.dew.root, dc.app.dew.width, dc.app.dew.height);
        dc.app.frame(0);
        const nodes = dc.app.dew.ui.store.length;
        if (dc.lastBuildError.length)
        {
            failures++;
            writeln("FAIL  ", what, ": ", dc.lastBuildError);
        }
        else
            writeln("ok    ", what, " (", nodes, " nodes)");
        stdout.flush();
    }

    void pump(Duration limit = 45.seconds)
    {
        const deadline = MonoTime.currTime + limit;
        while (MonoTime.currTime < deadline)
        {
            host.drain();
            dc.tick();
            if (uiPendingTasks() == 0)
            {
                Thread.sleep(50.msecs);
                if (host.drain() == 0 && uiPendingTasks() == 0)
                    break;
            }
            Thread.sleep(50.msecs);
        }
        if (uiPendingTasks() > 0)
            writeln("      (", uiPendingTasks(), " background task(s) still running)");
    }

    writeln("DevCentr Vibrato ", vibratoVersion, " self-test (headless, 1280x820)");
    foreach (p; 0 .. pageLabels.length)
    {
        dc.showPage(p);
        render(pageLabels[p] ~ " (loading)");
        pump();
        render(pageLabels[p]);
    }
    // Browse with a selected repository (toolbar, terminal, attached tools).
    if (dc.allRepos.length)
    {
        dc.page = Page.browse;
        dc.selectedRepoPath = dc.allRepos[0].fullPath;
        foreach (tab; 0 .. 2)
        {
            dc.repoTab = tab;
            render("Browse › " ~ dc.selectedRepoPath ~ (tab ? " › Terminal" : " › Overview"));
            pump(10.seconds);
            render("Browse › settled");
        }
        dc.repoTab = 0;
    }
    // Theme switch.
    dc.applyTheme(!dc.isDark, false);
    render("Home (theme toggled)");
    dc.applyTheme(!dc.isDark, false);

    // Dialogs.
    import modules.appearance.settings_dialog : showAppearanceSettingsDialog;
    import modules.content_create.installer_create : showNewInstallerDialog;
    import modules.content_create.project_create : showNewProjectDialog;
    import modules.content_create.ui : showNewFileLauncher;
    import modules.repo_tools.git_attributes_helper : showGitAttributesLocationsDialog;
    import modules.repo_tools.git_viewer_widget : showGitViewer;
    import modules.repo_tools.gitignore_viewer_widget : showGitignoreViewer;
    import modules.repo_tools.repo_init : showRepoInitDialog;
    import modules.vcs.git_performance_dialog : showGitPerformanceDialog;

    const repo = dc.selectedRepoPath.length ? dc.selectedRepoPath : getcwd();
    CreateContentOptions opts;
    opts.repoPath = repo;
    void delegate()[string] dialogs = [
        "Appearance": () { showAppearanceSettingsDialog(dc.dataRootPath); },
        "AI Config › Arrangement": () { showAIConfigDialog(repo, 0); },
        "AI Config › Providers": () { showAIConfigDialog(repo, 1); },
        "AI Config › MCP Setup": () { showAIConfigDialog(repo, 2); },
        "AI Config › Skills": () { showAIConfigDialog(repo, 3); },
        "Context7 submit": () { showContext7SubmitDialog(repo); },
        "Create content": () { showCreateContentMenu(opts); },
        "New file": () { showNewFileLauncher(opts); },
        "New project": () { showNewProjectDialog(repo); },
        "New installer": () { showNewInstallerDialog(repo, false); },
        "Repo init": () { showRepoInitDialog(repo, dc.installer); },
        "Gitignore viewer": () { showGitignoreViewer(repo, dc.installer); },
        "Git GUI selector": () { showGitGuiSelectorDialog(repo, dc.repoTools); },
        "Git viewer": () { showGitViewer(repo); },
        "Git performance": () { showGitPerformanceDialog(); },
        ".gitattributes": () { showGitAttributesLocationsDialog(repo); },
    ];
    foreach (name; dialogs.keys.sort)
    {
        dialogs[name]();
        render("Dialog " ~ name ~ " (opening)");
        pump(20.seconds);
        render("Dialog " ~ name);
        while (topModal() !is null)
            closeModal();
    }
    pump(5.seconds);
    writeln(failures ? "SELF-TEST FAILED: " : "SELF-TEST PASSED: ", failures, " failing screen(s); ",
        host.messages.length, " message box(es) shown");
    foreach (m; host.messages)
        writeln("      message: ", m.length > 160 ? m[0 .. 160] ~ "…" : m);
    logInfo("Self-test finished with " ~ to!string(failures) ~ " failure(s)");
    return failures ? 2 : 0;
}

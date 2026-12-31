module app;

import app_essentials;
import devcentr.ui : AppThemeOverride, DevCentrSidebarFooter, OpenInUniConfigRow,
    signalAppReadyFromArgs, ThemeSelectorCard, ThemeSelectorOptions, ThemeSyncClient, ThemeSyncMode;
import dui;
import dui.controls.icon_picker : AppIconChoice, IconBrandPicker;
import dui.icons_lucide;
import dui.layout.stack : SectionHeader;
import dui.render_settings : RenderingSettingsCard;
import dui.settings_shell : handleSettingsHotkeys, SettingsCategorySpec, SettingsChromeActions, SettingsShell, SettingsShellState;
import dui.updates_diagnostics;
import dui.whats_new : toWhatsNewReleases, WhatsNewActions, WhatsNewCards;
import dui.window.whats_new_window : showWhatsNewWindow;
import dui.window.icon_apply : applyWindowIconFromIco, updateStartMenuShortcutIcons;
import ui.kit;
import ui.context;
import ui.icons;
import ui.modal;
import modules.infra.changelog_data;
import modules.infra.logging;
import modules.infra.os_open : openUrlInBrowser;
import modules.infra.uniconfig_launch : openUniConfigHome, openWithUniConfig;
import modules.rules_editor.panel : RulesEditorPanel, ExtensionsStorePanel;
import modules.chat_search.panel : ChatSearchPanel;
import modules.trace_search.panel : TraceSearchPanel;
import modules.control_plane.tasks_panel : TasksPanel;
import modules.services.ai_config_dialog : showAIConfigDialog;
import modules.services.context7_submit_dialog : showContext7SubmitDialog;

import std.algorithm : max;
import std.file : exists, getcwd, mkdirRecurse, readText, thisExePath, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath;
import std.process : environment;
import std.string : strip;

version (Windows)
    import ui.host.win32;

enum string vibratoVersion = import("VERSION").strip;
enum string embeddedInstallerKdl = import("installer.kdl");

enum Page : size_t
{
    rules,
    chatSearch,
    traceSearch,
    tasks,
    extensions,
    settings,
}

immutable string[] pageLabels = [
    "Rules", "Chat Search", "Trace Search", "Task list", "Extensions",
];

/// Full-color UniConfig Config Panel app mark (dark slate tile + off-white cards + teal slider key).
static immutable IconGlyph appIconUniConfig = IconGlyph("uniconfig-app", 128f, [
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x18, 0x1A, 0x1F, 255), [
        IconPrim.rect(0f, 0f, 128f, 128f, 28f),
    ]),
    IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2A, 0x2F, 0x3A, 255), [
        IconPrim.rect(1f, 1f, 126f, 126f, 27f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xF4, 0xF4, 0xF5, 255), [
        IconPrim.rect(22f, 24f, 84f, 22f, 6f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x14, 0xB8, 0xA6, 255), [
        IconPrim.rect(22f, 53f, 84f, 22f, 6f),
        IconPrim.rect(68f, 44f, 18f, 12f, 3f),
        IconPrim.rect(42f, 72f, 18f, 12f, 3f),
    ]),
    IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xE4, 0xE4, 0xE7, 255), [
        IconPrim.rect(22f, 82f, 84f, 22f, 6f),
    ]),
]);

struct VibratoSettings
{
    bool autoCheckUpdates = true;
    bool showWhatsNewAfterUpdate = true;
    string lastSeenChangelogVersion;
    string selectedIconId = "prism-1p0";
}

class VibratoApp
{
    DuiApp duiApp;
    size_t page = Page.rules;
    size_t settingsTab = 0; // 0=General, 1=Appearance, 2=Updates, 3=What's new, 4=Icon History
    bool isDark = true;
    bool pendingWhatsNew;
    string dataRootPath;
    string settingsPath;
    string repoPath;
    VibratoSettings settings;
    SettingsShellState settingsShell;
    RenderPolicy renderPolicy;
    AppEssentials essentials;
    ThemeSyncClient themeSync;

    RulesEditorPanel rulesPanel;
    ChatSearchPanel chatPanel;
    TraceSearchPanel tracePanel;
    TasksPanel tasksPanel;
    ExtensionsStorePanel extensionsPanel;

    version (Windows)
        Win32Host host;

    this()
    {
        auto home = environment.get("USERPROFILE", environment.get("HOME", "."));
        dataRootPath = buildPath(home, ".dev-center");
        try mkdirRecurse(dataRootPath); catch (Exception) {}
        settingsPath = buildPath(dataRootPath, "vibrato-settings.json");
        repoPath = getcwd();
        loadSettings();
        initEssentials();
        initThemeSync();

        auto catalogPath = buildPath(dataRootPath, "extensions", "catalog.json");
        rulesPanel = new RulesEditorPanel(catalogPath, repoPath);
        rulesPanel.setRepo(repoPath);
        chatPanel = new ChatSearchPanel();
        tracePanel = new TraceSearchPanel();
        tasksPanel = new TasksPanel();
        extensionsPanel = new ExtensionsStorePanel(catalogPath);
    }

    private void loadSettings() @trusted
    {
        if (!exists(settingsPath))
        {
            // Fresh install: silently initialize lastSeenChangelogVersion.
            settings.lastSeenChangelogVersion = vibratoVersion;
            saveSettings();
            return;
        }
        try
        {
            auto j = parseJSON(readText(settingsPath));
            if (j.type == JSONType.object)
            {
                if ("autoCheckUpdates" in j)
                    settings.autoCheckUpdates = j["autoCheckUpdates"].type == JSONType.true_;
                if ("showWhatsNewAfterUpdate" in j)
                    settings.showWhatsNewAfterUpdate = j["showWhatsNewAfterUpdate"].type == JSONType.true_;
                if ("lastSeenChangelogVersion" in j && j["lastSeenChangelogVersion"].type == JSONType.string)
                    settings.lastSeenChangelogVersion = j["lastSeenChangelogVersion"].str;
                if ("selectedIconId" in j && j["selectedIconId"].type == JSONType.string)
                    settings.selectedIconId = j["selectedIconId"].str;
            }
        }
        catch (Exception) {}

        if (!settings.lastSeenChangelogVersion.length)
        {
            settings.lastSeenChangelogVersion = vibratoVersion;
            saveSettings();
        }
        else if (settings.lastSeenChangelogVersion != vibratoVersion && settings.showWhatsNewAfterUpdate)
        {
            // Upgrade detected: show What's new once and persist version.
            pendingWhatsNew = true;
            settings.lastSeenChangelogVersion = vibratoVersion;
            saveSettings();
        }
    }

    private void saveSettings() @trusted
    {
        try
        {
            JSONValue j = JSONValue([
                "autoCheckUpdates": JSONValue(settings.autoCheckUpdates),
                "showWhatsNewAfterUpdate": JSONValue(settings.showWhatsNewAfterUpdate),
                "lastSeenChangelogVersion": JSONValue(settings.lastSeenChangelogVersion),
                "selectedIconId": JSONValue(settings.selectedIconId),
            ]);
            write(settingsPath, j.toPrettyString());
        }
        catch (Exception) {}
    }

    private void initEssentials() @trusted
    {
        string exePath;
        try exePath = thisExePath(); catch (Exception) {}
        BuildInfo bi;
        bi.appId = "vibrato";
        bi.appName = "Vibrato";
        bi.appVersion = vibratoVersion;
        bi.toolkit = "D + dui / dew / tgc";
        bi.repoSlug = "dev-centr/vibrato";
        bi.wingetId = "DevCentr.Vibrato";
        bi.issuesUrl = "https://github.com/dev-centr/vibrato/issues";
        bi.homepageUrl = "https://devcentr.org/vibrato";
        bi.logsDir = buildPath(dataRootPath, "logs");
        bi.configDir = dataRootPath;
        bi.dataDir = dataRootPath;
        bi.executablePath = exePath;
        bi.quietInstallerArgs = ["/S"];
        bi.relaunchAfterInstall = true;
        auto decl = loadBundledUpdateConfig(exePath, embeddedInstallerKdl);
        applyDeclarativeUpdateConfig(bi, decl);
        essentials = new AppEssentials(bi, false);
        essentials.setAutoCheck(settings.autoCheckUpdates);
        essentials.onStateChanged = () @trusted { duiApp.requestRebuild(); };
    }

    private void initThemeSync() @trusted
    {
        if (themeSync !is null)
            return;
        themeSync = new ThemeSyncClient("vibrato", AppThemeOverride.init,
            (ThemeTokens nextTokens, bool dark, long) @trusted {
                isDark = dark;
                const float lerpMs = duiApp.anims.reducedMotion ? 0f : themeSync.lerpDurationMs;
                duiApp.theme.setTokens(nextTokens, dark ? ThemeMode.dark : ThemeMode.light, lerpMs);
                duiApp.dew.windowBackground = duiApp.theme.current.colors.windowBackground;
                version (Windows)
                {
                    if (host !is null)
                    {
                        host.themeChanged(dark);
                        host.syncWindowBackground(duiApp.theme.current.colors.windowBackground);
                        host.startAnimTimer();
                        host.invalidate();
                    }
                }
                duiApp.requestRebuild();
            });
        auto initToks = themeSync.resolveCurrentTokens(isDark);
        duiApp.theme.setTokens(initToks, isDark ? ThemeMode.dark : ThemeMode.light, 0f);
        duiApp.dew.windowBackground = initToks.colors.windowBackground;
    }

    void toggleTheme() @trusted
    {
        if (themeSync !is null)
        {
            themeSync.toggleGlobalLightDark();
            return;
        }
        isDark = !isDark;
        duiApp.theme.reset(isDark ? ThemeMode.dark : ThemeMode.light);
        version (Windows)
        {
            if (host !is null)
                host.themeChanged(isDark);
        }
        duiApp.requestRebuild();
    }

    private ClickHandler makeNavClick(size_t idx) @trusted
    {
        return () @trusted {
            page = idx;
            duiApp.requestRebuild();
        };
    }

    private ClickHandler makeChangelogSettingClick(string target) @trusted
    {
        return () @trusted {
            settingsTab = target == "updates" ? 1 : 0;
            duiApp.requestRebuild();
        };
    }

    private ClickHandler makeOpenUrlClick(string url) @trusted
    {
        return () @trusted { openUrlInBrowser(url); };
    }

    private void openNotesUrl(string url) @trusted { openUrlInBrowser(url); }

    void presentWhatsNewWindow() @trusted
    {
        pendingWhatsNew = false;
        WhatsNewActions acts;
        acts.onOpenUrl = (string url) @safe { openNotesUrl(url); };
        acts.onOpenSetting = (string target) @safe {
            page = Page.settings;
            settingsTab = target == "updates" ? 2 : 0;
            duiApp.requestRebuild();
        };
        version (Windows)
            showWhatsNewWindow(host !is null ? cast(void*) host.hwnd : null, "Vibrato", vibratoVersion,
                toWhatsNewReleases(vibratoChangelogReleases), acts, isDark);
    }

    private void applySelectedIcon(string iconId) @trusted
    {
        import std.path : dirName;
        string rel;
        switch (iconId)
        {
        case "cursive-1p25":
            settings.selectedIconId = "cursive-1p25";
            rel = buildPath("assets", "icons", "chromatic", "10-cursive-v-1p25-rgb.ico");
            break;
        case "cursive-1p5":
            settings.selectedIconId = "cursive-1p5";
            rel = buildPath("assets", "icons", "chromatic", "05-cursive-v-1p5-rgb.ico");
            break;
        case "original":
            settings.selectedIconId = "original";
            rel = buildPath("assets", "icons", "history", "vibrato.ico");
            break;
        case "upgraded":
            settings.selectedIconId = "upgraded";
            rel = buildPath("assets", "icons", "history", "vibrato-v0.4-upgraded.ico");
            break;
        default:
            settings.selectedIconId = "prism-1p0";
            rel = buildPath("assets", "icons", "vibrato.ico");
            break;
        }
        saveSettings();
        string icoPath;
        try
        {
            const exeDir = dirName(thisExePath());
            foreach (cand; [
                buildPath(exeDir, rel),
                buildPath(getcwd(), rel),
                buildPath(getcwd(), "app", rel),
            ])
            {
                if (exists(cand))
                {
                    icoPath = cand;
                    break;
                }
            }
        }
        catch (Exception) {}
        version (Windows)
        {
            if (icoPath.length)
            {
                if (host !is null && host.hwnd !is null)
                    applyWindowIconFromIco(host.hwnd, icoPath);
                updateStartMenuShortcutIcons(["Vibrato.lnk"], icoPath);
            }
        }
        duiApp.requestRebuild();
    }

    private Widget buildSettingsPage() @trusted
    {
        static immutable SettingsCategorySpec[5] cats = [
            SettingsCategorySpec("general", "General", "Workspace defaults and update checks.", null, "Filter general settings…"),
            SettingsCategorySpec("appearance", "Appearance", "Themes, accents, and 2D/font rendering.", null, "Filter appearance settings…"),
            SettingsCategorySpec("updates", "Updates & Diagnostics", "Version, updates, debug info, and logs.", null, "Filter updates…"),
            SettingsCategorySpec("whatsNew", "What's new", "Release highlights for Vibrato.", null, "Filter highlights…"),
            SettingsCategorySpec("icons", "Icon History", "Switch live between restored original and v0.4.0 icons.", null, "Filter icons…"),
        ];
        static immutable string[5] catIds = ["general", "appearance", "updates", "whatsNew", "icons"];
        if (settingsTab >= catIds.length)
            settingsTab = 0;
        settingsShell.activeCategoryId = catIds[settingsTab];
        const float availW = max(320f, uiViewportWidth() - 216f - 236f - 64f);

        Widget body;
        if (settingsTab == 0)
        {
            body = Col(
                Card(
                    SectionHeader("Workspace Settings"),
                    Muted("Vibrato stores settings in " ~ settingsPath ~ "."),
                    Toggle("Check for updates automatically", settings.autoCheckUpdates, (bool on) @trusted {
                        settings.autoCheckUpdates = on;
                        if (essentials !is null) essentials.setAutoCheck(on);
                        saveSettings();
                        duiApp.requestRebuild();
                    }),
                    Toggle("Show What's new after an update", settings.showWhatsNewAfterUpdate, (bool on) @trusted {
                        settings.showWhatsNewAfterUpdate = on;
                        saveSettings();
                        duiApp.requestRebuild();
                    })
                )
            ).spacing(12);
        }
        else if (settingsTab == 1)
        {
            ThemeSelectorOptions sopts;
            sopts.showFullPaletteByDefault = false;
            sopts.maxWidth = availW;
            body = Col(
                ThemeSelectorCard(themeSync, sopts, () @trusted { duiApp.requestRebuild(); }),
                RenderingSettingsCard(renderPolicy, (RenderPolicy next) @trusted {
                    renderPolicy = next;
                    duiApp.dew.renderPolicy = next;
                    duiApp.requestRebuild();
                }, null, "settings.rendering", availW)
            ).spacing(12);
        }
        else if (settingsTab == 2)
        {
            auto snap = essentials !is null ? essentials.snapshot() : UpdatesDiagnosticsSnapshot.init;
            body = Col(
                Card(
                    SectionHeader("Version & Updates"),
                    KeyValue("Version", "v" ~ (snap.currentVersion.length ? snap.currentVersion : vibratoVersion)),
                    KeyValue("Channel", snap.installChannel.length ? snap.installChannel : "dev"),
                    Muted(snap.statusMessage.length ? snap.statusMessage : "Ready."),
                    Actions(
                        Act("Check for updates", () @trusted {
                            if (essentials !is null) essentials.checkForUpdates();
                            duiApp.requestRebuild();
                        }, ButtonVariant.accent),
                        Act("Releases", () @trusted {
                            openUrlInBrowser("https://github.com/dev-centr/vibrato/releases");
                        })
                    )
                ),
                Card(
                    SectionHeader("Debug Information"),
                    KeyValue("OS / Toolkit", "D + dui / dew / tgc"),
                    KeyValue("Config dir", dataRootPath),
                    Actions(
                        Act("Copy debug info", () @trusted {
                            if (essentials !is null) essentials.copyDebugInfo();
                        }),
                        Act("Export debug dump…", () @trusted {
                            if (essentials !is null) essentials.exportDebugDumpFile();
                        })
                    )
                ),
                Card(
                    SectionHeader("Application Logs"),
                    Muted(snap.logFilePath.length ? snap.logFilePath : buildPath(dataRootPath, "logs")),
                    Actions(
                        Act("Open log file", () @trusted {
                            if (essentials !is null) essentials.openLogFile();
                        }),
                        Act("Open logs folder", () @trusted {
                            if (essentials !is null) essentials.openLogsFolder();
                        })
                    )
                )
            ).spacing(12);
        }
        else if (settingsTab == 3)
        {
            WhatsNewActions acts;
            acts.onOpenUrl = (string url) @safe { openNotesUrl(url); };
            acts.onOpenSetting = (string target) @safe {
                settingsTab = target == "updates" ? 2 : 0;
                duiApp.requestRebuild();
            };
            body = Col(
                Btn("Open What's new window", () @trusted { presentWhatsNewWindow(); }, ButtonVariant.bordered),
                WhatsNewCards("Vibrato", toWhatsNewReleases(vibratoChangelogReleases), acts)
            ).spacing(12);
        }
        else
        {
            static immutable IconGlyph iconVibratoUpgraded = IconGlyph("vibrato-upgraded", 128f, [
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x20, 0x32, 255), [
                    IconPrim.rect(0f, 0f, 128f, 128f, 28f),
                ]),
                IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2A, 0x39, 0x52, 255), [
                    IconPrim.rect(1f, 1f, 126f, 126f, 27f),
                ]),
                IconLayer(IconColorSlot.custom, false, 11f, true, ColorRgba(0xE8, 0xEE, 0xF7, 255), [
                    IconPrim.moveTo(20f, 40f),
                    IconPrim.cubicTo(36f, 10f, 52f, 108f, 68f, 108f),
                    IconPrim.cubicTo(84f, 108f, 96f, 36f, 108f, 46f),
                ]),
            ]);
            static immutable IconGlyph iconVibratoOriginal = IconGlyph("vibrato-original", 48f, [
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x20, 0x32, 255), [
                    IconPrim.rect(0f, 0f, 48f, 48f, 11f),
                ]),
                IconLayer(IconColorSlot.custom, false, 0.75f, true, ColorRgba(0x2A, 0x39, 0x52, 255), [
                    IconPrim.rect(0.375f, 0.375f, 47.25f, 47.25f, 10.625f),
                ]),
                IconLayer(IconColorSlot.custom, false, 4.485f, true, ColorRgba(0xE8, 0xEE, 0xF7, 255), [
                    IconPrim.moveTo(5.77f, 11.17f),
                    IconPrim.cubicTo(6.98f, 7.81f, 8.20f, 5.85f, 9.41f, 5.85f),
                    IconPrim.cubicTo(12.08f, 5.85f, 14.39f, 14.96f, 16.71f, 24.00f),
                    IconPrim.cubicTo(19.02f, 33.04f, 21.33f, 42.15f, 24.00f, 42.15f),
                    IconPrim.cubicTo(26.67f, 42.15f, 28.98f, 33.04f, 31.29f, 24.00f),
                    IconPrim.cubicTo(33.61f, 14.96f, 35.92f, 5.85f, 38.59f, 5.85f),
                    IconPrim.cubicTo(39.80f, 5.85f, 41.02f, 7.81f, 42.23f, 11.17f),
                ]),
            ]);
            static immutable IconGlyph iconVibratoPrism1p0 = IconGlyph("vibrato-app", 128f, [
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x20, 0x32, 255), [
                    IconPrim.rect(0f, 0f, 128f, 128f, 28.0f),
                ]),
                IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2A, 0x39, 0x52, 255), [
                    IconPrim.rect(1f, 1f, 126f, 126f, 27.0f),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(9.00f, 41.44f),
                    IconPrim.cubicTo(19.05f, 41.44f, 27.78f, 52.76f, 36.50f, 64.00f),
                    IconPrim.cubicTo(27.78f, 54.44f, 19.05f, 44.80f, 9.00f, 44.80f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(36.50f, 64.00f),
                    IconPrim.cubicTo(45.22f, 75.24f, 53.95f, 86.56f, 64.00f, 86.56f),
                    IconPrim.cubicTo(74.05f, 86.56f, 82.78f, 75.24f, 91.50f, 64.00f),
                    IconPrim.cubicTo(82.78f, 73.56f, 74.05f, 83.20f, 64.00f, 83.20f),
                    IconPrim.cubicTo(53.95f, 83.20f, 45.22f, 73.56f, 36.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(91.50f, 64.00f),
                    IconPrim.cubicTo(100.22f, 52.76f, 108.95f, 41.44f, 119.00f, 41.44f),
                    IconPrim.lineTo(119.00f, 44.80f),
                    IconPrim.cubicTo(108.95f, 44.80f, 100.22f, 54.44f, 91.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(9.00f, 38.08f),
                    IconPrim.cubicTo(19.05f, 38.08f, 27.78f, 51.09f, 36.50f, 64.00f),
                    IconPrim.cubicTo(27.78f, 52.76f, 19.05f, 41.44f, 9.00f, 41.44f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(36.50f, 64.00f),
                    IconPrim.cubicTo(45.22f, 76.91f, 53.95f, 89.92f, 64.00f, 89.92f),
                    IconPrim.cubicTo(74.05f, 89.92f, 82.78f, 76.91f, 91.50f, 64.00f),
                    IconPrim.cubicTo(82.78f, 75.24f, 74.05f, 86.56f, 64.00f, 86.56f),
                    IconPrim.cubicTo(53.95f, 86.56f, 45.22f, 75.24f, 36.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(91.50f, 64.00f),
                    IconPrim.cubicTo(100.22f, 51.09f, 108.95f, 38.08f, 119.00f, 38.08f),
                    IconPrim.lineTo(119.00f, 41.44f),
                    IconPrim.cubicTo(108.95f, 41.44f, 100.22f, 52.76f, 91.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(9.00f, 22.72f),
                    IconPrim.cubicTo(19.05f, 22.72f, 27.78f, 43.44f, 36.50f, 64.00f),
                    IconPrim.cubicTo(27.78f, 51.09f, 19.05f, 38.08f, 9.00f, 38.08f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(36.50f, 64.00f),
                    IconPrim.cubicTo(45.22f, 84.56f, 53.95f, 105.28f, 64.00f, 105.28f),
                    IconPrim.cubicTo(74.05f, 105.28f, 82.78f, 84.56f, 91.50f, 64.00f),
                    IconPrim.cubicTo(82.78f, 76.91f, 74.05f, 89.92f, 64.00f, 89.92f),
                    IconPrim.cubicTo(53.95f, 89.92f, 45.22f, 76.91f, 36.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(91.50f, 64.00f),
                    IconPrim.cubicTo(100.22f, 43.44f, 108.95f, 22.72f, 119.00f, 22.72f),
                    IconPrim.lineTo(119.00f, 38.08f),
                    IconPrim.cubicTo(108.95f, 38.08f, 100.22f, 51.09f, 91.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(9.00f, 19.36f),
                    IconPrim.cubicTo(19.05f, 19.36f, 27.78f, 41.76f, 36.50f, 64.00f),
                    IconPrim.cubicTo(27.78f, 43.44f, 19.05f, 22.72f, 9.00f, 22.72f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(36.50f, 64.00f),
                    IconPrim.cubicTo(45.22f, 86.24f, 53.95f, 108.64f, 64.00f, 108.64f),
                    IconPrim.cubicTo(74.05f, 108.64f, 82.78f, 86.24f, 91.50f, 64.00f),
                    IconPrim.cubicTo(82.78f, 84.56f, 74.05f, 105.28f, 64.00f, 105.28f),
                    IconPrim.cubicTo(53.95f, 105.28f, 45.22f, 84.56f, 36.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(91.50f, 64.00f),
                    IconPrim.cubicTo(100.22f, 41.76f, 108.95f, 19.36f, 119.00f, 19.36f),
                    IconPrim.lineTo(119.00f, 22.72f),
                    IconPrim.cubicTo(108.95f, 22.72f, 100.22f, 43.44f, 91.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(9.00f, 16.00f),
                    IconPrim.cubicTo(19.05f, 16.00f, 27.78f, 40.09f, 36.50f, 64.00f),
                    IconPrim.cubicTo(27.78f, 41.76f, 19.05f, 19.36f, 9.00f, 19.36f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(36.50f, 64.00f),
                    IconPrim.cubicTo(45.22f, 87.91f, 53.95f, 112.00f, 64.00f, 112.00f),
                    IconPrim.cubicTo(74.05f, 112.00f, 82.78f, 87.91f, 91.50f, 64.00f),
                    IconPrim.cubicTo(82.78f, 86.24f, 74.05f, 108.64f, 64.00f, 108.64f),
                    IconPrim.cubicTo(53.95f, 108.64f, 45.22f, 86.24f, 36.50f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(91.50f, 64.00f),
                    IconPrim.cubicTo(100.22f, 40.09f, 108.95f, 16.00f, 119.00f, 16.00f),
                    IconPrim.lineTo(119.00f, 19.36f),
                    IconPrim.cubicTo(108.95f, 19.36f, 100.22f, 41.76f, 91.50f, 64.00f),
                    IconPrim.close(),
                ]),
            ]);
            static immutable IconGlyph iconVibratoPrism1p25 = IconGlyph("vibrato-prism-1p25", 128f, [
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x20, 0x32, 255), [
                    IconPrim.rect(0f, 0f, 128f, 128f, 28.0f),
                ]),
                IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2A, 0x39, 0x52, 255), [
                    IconPrim.rect(1f, 1f, 126f, 126f, 27.0f),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(11.73f, 64.00f, 15.47f, 47.89f, 19.20f, 46.48f),
                    IconPrim.cubicTo(26.67f, 43.66f, 34.13f, 52.33f, 41.60f, 64.00f),
                    IconPrim.cubicTo(34.13f, 54.07f, 26.67f, 46.69f, 19.20f, 49.09f),
                    IconPrim.cubicTo(15.47f, 50.29f, 11.73f, 64.00f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(41.60f, 64.00f),
                    IconPrim.cubicTo(49.07f, 75.67f, 56.53f, 87.50f, 64.00f, 87.50f),
                    IconPrim.cubicTo(71.47f, 87.50f, 78.93f, 75.67f, 86.40f, 64.00f),
                    IconPrim.cubicTo(78.93f, 73.93f, 71.47f, 84.00f, 64.00f, 84.00f),
                    IconPrim.cubicTo(56.53f, 84.00f, 49.07f, 73.93f, 41.60f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(86.40f, 64.00f),
                    IconPrim.cubicTo(93.87f, 52.33f, 101.33f, 43.66f, 108.80f, 46.48f),
                    IconPrim.cubicTo(112.53f, 47.89f, 116.27f, 64.00f, 120.00f, 64.00f),
                    IconPrim.cubicTo(116.27f, 64.00f, 112.53f, 50.29f, 108.80f, 49.09f),
                    IconPrim.cubicTo(101.33f, 46.69f, 93.87f, 54.07f, 86.40f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(11.73f, 64.00f, 15.47f, 45.49f, 19.20f, 43.87f),
                    IconPrim.cubicTo(26.67f, 40.63f, 34.13f, 50.59f, 41.60f, 64.00f),
                    IconPrim.cubicTo(34.13f, 52.33f, 26.67f, 43.66f, 19.20f, 46.48f),
                    IconPrim.cubicTo(15.47f, 47.89f, 11.73f, 64.00f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(41.60f, 64.00f),
                    IconPrim.cubicTo(49.07f, 77.41f, 56.53f, 91.00f, 64.00f, 91.00f),
                    IconPrim.cubicTo(71.47f, 91.00f, 78.93f, 77.41f, 86.40f, 64.00f),
                    IconPrim.cubicTo(78.93f, 75.67f, 71.47f, 87.50f, 64.00f, 87.50f),
                    IconPrim.cubicTo(56.53f, 87.50f, 49.07f, 75.67f, 41.60f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(86.40f, 64.00f),
                    IconPrim.cubicTo(93.87f, 50.59f, 101.33f, 40.63f, 108.80f, 43.87f),
                    IconPrim.cubicTo(112.53f, 45.49f, 116.27f, 64.00f, 120.00f, 64.00f),
                    IconPrim.cubicTo(116.27f, 64.00f, 112.53f, 47.89f, 108.80f, 46.48f),
                    IconPrim.cubicTo(101.33f, 43.66f, 93.87f, 52.33f, 86.40f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(11.73f, 64.00f, 15.47f, 34.52f, 19.20f, 31.94f),
                    IconPrim.cubicTo(26.67f, 26.77f, 34.13f, 42.65f, 41.60f, 64.00f),
                    IconPrim.cubicTo(34.13f, 50.59f, 26.67f, 40.63f, 19.20f, 43.87f),
                    IconPrim.cubicTo(15.47f, 45.49f, 11.73f, 64.00f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(41.60f, 64.00f),
                    IconPrim.cubicTo(49.07f, 85.35f, 56.53f, 107.00f, 64.00f, 107.00f),
                    IconPrim.cubicTo(71.47f, 107.00f, 78.93f, 85.35f, 86.40f, 64.00f),
                    IconPrim.cubicTo(78.93f, 77.41f, 71.47f, 91.00f, 64.00f, 91.00f),
                    IconPrim.cubicTo(56.53f, 91.00f, 49.07f, 77.41f, 41.60f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(86.40f, 64.00f),
                    IconPrim.cubicTo(93.87f, 42.65f, 101.33f, 26.77f, 108.80f, 31.94f),
                    IconPrim.cubicTo(112.53f, 34.52f, 116.27f, 64.00f, 120.00f, 64.00f),
                    IconPrim.cubicTo(116.27f, 64.00f, 112.53f, 45.49f, 108.80f, 43.87f),
                    IconPrim.cubicTo(101.33f, 40.63f, 93.87f, 50.59f, 86.40f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(11.73f, 64.00f, 15.47f, 32.12f, 19.20f, 29.33f),
                    IconPrim.cubicTo(26.67f, 23.74f, 34.13f, 40.91f, 41.60f, 64.00f),
                    IconPrim.cubicTo(34.13f, 42.65f, 26.67f, 26.77f, 19.20f, 31.94f),
                    IconPrim.cubicTo(15.47f, 34.52f, 11.73f, 64.00f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(41.60f, 64.00f),
                    IconPrim.cubicTo(49.07f, 87.09f, 56.53f, 110.50f, 64.00f, 110.50f),
                    IconPrim.cubicTo(71.47f, 110.50f, 78.93f, 87.09f, 86.40f, 64.00f),
                    IconPrim.cubicTo(78.93f, 85.35f, 71.47f, 107.00f, 64.00f, 107.00f),
                    IconPrim.cubicTo(56.53f, 107.00f, 49.07f, 85.35f, 41.60f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(86.40f, 64.00f),
                    IconPrim.cubicTo(93.87f, 40.91f, 101.33f, 23.74f, 108.80f, 29.33f),
                    IconPrim.cubicTo(112.53f, 32.12f, 116.27f, 64.00f, 120.00f, 64.00f),
                    IconPrim.cubicTo(116.27f, 64.00f, 112.53f, 34.52f, 108.80f, 31.94f),
                    IconPrim.cubicTo(101.33f, 26.77f, 93.87f, 42.65f, 86.40f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(11.73f, 64.00f, 15.47f, 29.72f, 19.20f, 26.72f),
                    IconPrim.cubicTo(26.67f, 20.71f, 34.13f, 39.17f, 41.60f, 64.00f),
                    IconPrim.cubicTo(34.13f, 40.91f, 26.67f, 23.74f, 19.20f, 29.33f),
                    IconPrim.cubicTo(15.47f, 32.12f, 11.73f, 64.00f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(41.60f, 64.00f),
                    IconPrim.cubicTo(49.07f, 88.83f, 56.53f, 114.00f, 64.00f, 114.00f),
                    IconPrim.cubicTo(71.47f, 114.00f, 78.93f, 88.83f, 86.40f, 64.00f),
                    IconPrim.cubicTo(78.93f, 87.09f, 71.47f, 110.50f, 64.00f, 110.50f),
                    IconPrim.cubicTo(56.53f, 110.50f, 49.07f, 87.09f, 41.60f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(86.40f, 64.00f),
                    IconPrim.cubicTo(93.87f, 39.17f, 101.33f, 20.71f, 108.80f, 26.72f),
                    IconPrim.cubicTo(112.53f, 29.72f, 116.27f, 64.00f, 120.00f, 64.00f),
                    IconPrim.cubicTo(116.27f, 64.00f, 112.53f, 32.12f, 108.80f, 29.33f),
                    IconPrim.cubicTo(101.33f, 23.74f, 93.87f, 40.91f, 86.40f, 64.00f),
                    IconPrim.close(),
                ]),
            ]);
            static immutable IconGlyph iconVibratoPrism1p5 = IconGlyph("vibrato-prism-1p5", 128f, [
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x16, 0x20, 0x32, 255), [
                    IconPrim.rect(0f, 0f, 128f, 128f, 28.0f),
                ]),
                IconLayer(IconColorSlot.custom, false, 2f, true, ColorRgba(0x2A, 0x39, 0x52, 255), [
                    IconPrim.rect(1f, 1f, 126f, 126f, 27.0f),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(13.92f, 52.76f, 19.85f, 41.44f, 26.67f, 41.44f),
                    IconPrim.cubicTo(33.49f, 41.44f, 39.41f, 52.76f, 45.33f, 64.00f),
                    IconPrim.cubicTo(39.41f, 54.44f, 33.49f, 44.80f, 26.67f, 44.80f),
                    IconPrim.cubicTo(19.85f, 44.80f, 13.92f, 54.44f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(45.33f, 64.00f),
                    IconPrim.cubicTo(51.25f, 75.24f, 57.18f, 86.56f, 64.00f, 86.56f),
                    IconPrim.cubicTo(70.82f, 86.56f, 76.75f, 75.24f, 82.67f, 64.00f),
                    IconPrim.cubicTo(76.75f, 73.56f, 70.82f, 83.20f, 64.00f, 83.20f),
                    IconPrim.cubicTo(57.18f, 83.20f, 51.25f, 73.56f, 45.33f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0x2E, 0x3B, 255), [
                    IconPrim.moveTo(82.67f, 64.00f),
                    IconPrim.cubicTo(88.59f, 52.76f, 94.51f, 41.44f, 101.33f, 41.44f),
                    IconPrim.cubicTo(108.15f, 41.44f, 114.08f, 52.76f, 120.00f, 64.00f),
                    IconPrim.cubicTo(114.08f, 54.44f, 108.15f, 44.80f, 101.33f, 44.80f),
                    IconPrim.cubicTo(94.51f, 44.80f, 88.59f, 54.44f, 82.67f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(13.92f, 51.09f, 19.85f, 38.08f, 26.67f, 38.08f),
                    IconPrim.cubicTo(33.49f, 38.08f, 39.41f, 51.09f, 45.33f, 64.00f),
                    IconPrim.cubicTo(39.41f, 52.76f, 33.49f, 41.44f, 26.67f, 41.44f),
                    IconPrim.cubicTo(19.85f, 41.44f, 13.92f, 52.76f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(45.33f, 64.00f),
                    IconPrim.cubicTo(51.25f, 76.91f, 57.18f, 89.92f, 64.00f, 89.92f),
                    IconPrim.cubicTo(70.82f, 89.92f, 76.75f, 76.91f, 82.67f, 64.00f),
                    IconPrim.cubicTo(76.75f, 75.24f, 70.82f, 86.56f, 64.00f, 86.56f),
                    IconPrim.cubicTo(57.18f, 86.56f, 51.25f, 75.24f, 45.33f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xE4, 0x5E, 255), [
                    IconPrim.moveTo(82.67f, 64.00f),
                    IconPrim.cubicTo(88.59f, 51.09f, 94.51f, 38.08f, 101.33f, 38.08f),
                    IconPrim.cubicTo(108.15f, 38.08f, 114.08f, 51.09f, 120.00f, 64.00f),
                    IconPrim.cubicTo(114.08f, 52.76f, 108.15f, 41.44f, 101.33f, 41.44f),
                    IconPrim.cubicTo(94.51f, 41.44f, 88.59f, 52.76f, 82.67f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(13.92f, 43.44f, 19.85f, 22.72f, 26.67f, 22.72f),
                    IconPrim.cubicTo(33.49f, 22.72f, 39.41f, 43.44f, 45.33f, 64.00f),
                    IconPrim.cubicTo(39.41f, 51.09f, 33.49f, 38.08f, 26.67f, 38.08f),
                    IconPrim.cubicTo(19.85f, 38.08f, 13.92f, 51.09f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(45.33f, 64.00f),
                    IconPrim.cubicTo(51.25f, 84.56f, 57.18f, 105.28f, 64.00f, 105.28f),
                    IconPrim.cubicTo(70.82f, 105.28f, 76.75f, 84.56f, 82.67f, 64.00f),
                    IconPrim.cubicTo(76.75f, 76.91f, 70.82f, 89.92f, 64.00f, 89.92f),
                    IconPrim.cubicTo(57.18f, 89.92f, 51.25f, 76.91f, 45.33f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0xFF, 0xFF, 0xFF, 255), [
                    IconPrim.moveTo(82.67f, 64.00f),
                    IconPrim.cubicTo(88.59f, 43.44f, 94.51f, 22.72f, 101.33f, 22.72f),
                    IconPrim.cubicTo(108.15f, 22.72f, 114.08f, 43.44f, 120.00f, 64.00f),
                    IconPrim.cubicTo(114.08f, 51.09f, 108.15f, 38.08f, 101.33f, 38.08f),
                    IconPrim.cubicTo(94.51f, 38.08f, 88.59f, 51.09f, 82.67f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(13.92f, 41.76f, 19.85f, 19.36f, 26.67f, 19.36f),
                    IconPrim.cubicTo(33.49f, 19.36f, 39.41f, 41.76f, 45.33f, 64.00f),
                    IconPrim.cubicTo(39.41f, 43.44f, 33.49f, 22.72f, 26.67f, 22.72f),
                    IconPrim.cubicTo(19.85f, 22.72f, 13.92f, 43.44f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(45.33f, 64.00f),
                    IconPrim.cubicTo(51.25f, 86.24f, 57.18f, 108.64f, 64.00f, 108.64f),
                    IconPrim.cubicTo(70.82f, 108.64f, 76.75f, 86.24f, 82.67f, 64.00f),
                    IconPrim.cubicTo(76.75f, 84.56f, 70.82f, 105.28f, 64.00f, 105.28f),
                    IconPrim.cubicTo(57.18f, 105.28f, 51.25f, 84.56f, 45.33f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x22, 0xEE, 0xFF, 255), [
                    IconPrim.moveTo(82.67f, 64.00f),
                    IconPrim.cubicTo(88.59f, 41.76f, 94.51f, 19.36f, 101.33f, 19.36f),
                    IconPrim.cubicTo(108.15f, 19.36f, 114.08f, 41.76f, 120.00f, 64.00f),
                    IconPrim.cubicTo(114.08f, 43.44f, 108.15f, 22.72f, 101.33f, 22.72f),
                    IconPrim.cubicTo(94.51f, 22.72f, 88.59f, 43.44f, 82.67f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(8.00f, 64.00f),
                    IconPrim.cubicTo(13.92f, 40.09f, 19.85f, 16.00f, 26.67f, 16.00f),
                    IconPrim.cubicTo(33.49f, 16.00f, 39.41f, 40.09f, 45.33f, 64.00f),
                    IconPrim.cubicTo(39.41f, 41.76f, 33.49f, 19.36f, 26.67f, 19.36f),
                    IconPrim.cubicTo(19.85f, 19.36f, 13.92f, 41.76f, 8.00f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(45.33f, 64.00f),
                    IconPrim.cubicTo(51.25f, 87.91f, 57.18f, 112.00f, 64.00f, 112.00f),
                    IconPrim.cubicTo(70.82f, 112.00f, 76.75f, 87.91f, 82.67f, 64.00f),
                    IconPrim.cubicTo(76.75f, 86.24f, 70.82f, 108.64f, 64.00f, 108.64f),
                    IconPrim.cubicTo(57.18f, 108.64f, 51.25f, 86.24f, 45.33f, 64.00f),
                    IconPrim.close(),
                ]),
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x2D, 0x7B, 0xFF, 255), [
                    IconPrim.moveTo(82.67f, 64.00f),
                    IconPrim.cubicTo(88.59f, 40.09f, 94.51f, 16.00f, 101.33f, 16.00f),
                    IconPrim.cubicTo(108.15f, 16.00f, 114.08f, 40.09f, 120.00f, 64.00f),
                    IconPrim.cubicTo(114.08f, 41.76f, 108.15f, 19.36f, 101.33f, 19.36f),
                    IconPrim.cubicTo(94.51f, 19.36f, 88.59f, 41.76f, 82.67f, 64.00f),
                    IconPrim.close(),
                ]),
            ]);
            AppIconChoice[5] choices = [
                AppIconChoice("prism-1p0", "#11 · 1.00p RGB Prism", "Exact 360° trough-centered cosine prism.", "default", &iconVibratoPrism1p0, "assets/icons/vibrato.ico"),
                AppIconChoice("cursive-1p25", "#10 · 1.25p Cursive V", "Canonical Vibrato span with tapered tips.", "saved", &iconVibratoPrism1p25, "assets/icons/chromatic/10-cursive-v-1p25-rgb.ico"),
                AppIconChoice("cursive-1p5", "#05 · 1.50p Cursive V", "Three half-periods with full arches to y=0.", "saved", &iconVibratoPrism1p5, "assets/icons/chromatic/05-cursive-v-1p5-rgb.ico"),
                AppIconChoice("original", "00 · Original Wave", "Symmetric trough-centered single stroke.", "history", &iconVibratoOriginal, "assets/icons/history/vibrato.ico"),
                AppIconChoice("upgraded", "v0.4.0 Wave", "Asymmetric expressive sine wave tile.", "history", &iconVibratoUpgraded, "assets/icons/history/vibrato-v0.4-upgraded.ico"),
            ];
            body = Col(
                Card(
                    SectionHeader("Icon History"),
                    Muted("Pick which icon appears in the window titlebar, taskbar, and Start Menu shortcut. Originals live in app/assets/icons/history/."),
                    IconBrandPicker(choices[], settings.selectedIconId, (string id) @trusted {
                        applySelectedIcon(id);
                    }, availW)
                )
            ).spacing(12);
        }

        SettingsChromeActions acts;
        acts.onOpenUniConfig = () @trusted {
            if (!openWithUniConfig(settingsPath))
                openUniConfigHome();
        };
        acts.uniConfigIcon = &appIconUniConfig;
        acts.onToggleLightDark = () @trusted { toggleTheme(); };
        acts.isDark = isDark;
        acts.title = "Settings";
        acts.appBadge = "v" ~ vibratoVersion;

        return SettingsShell(cats[], settingsShell, body, acts, (string cid) @safe {
            foreach (i, id; catIds)
                if (id == cid)
                    settingsTab = i;
            duiApp.requestRebuild();
        }, null, 236f, true, true);
    }

    Widget build() @trusted
    {
        beginKitBuild(duiApp.theme.current, uiViewportWidth() - 260f);
        static immutable const(IconGlyph)*[5] navIcons = [
            &iconRules,
            &iconAnalysis,
            &iconWorkflows,
            &iconTasks,
            &iconExtensions,
        ];
        static immutable string[5] navKeys = [
            "nav:rules",
            "nav:chat",
            "nav:trace",
            "nav:tasks",
            "nav:extensions",
        ];
        Widget[] navItems;
        foreach (i, lbl; pageLabels)
        {
            navItems ~= NavRow(navIcons[i], lbl, page == i, makeNavClick(i), navKeys[i]);
        }
        auto sidebarFooter = DevCentrSidebarFooter(
            makeNavClick(Page.settings), page == Page.settings, "nav:settings");

        auto sidebar = hintSurface(
            VStack(
                VStack(navItems).spacing(3).paddingXY(10, 4).flexGrow(1).width(Length.percent(100)).alignItems(AlignItems.Stretch),
                sidebarFooter
            ).spacing(6).paddingXY(0, 8).width(216f).height(Length.percent(100)).clipContent(true).alignItems(AlignItems.Stretch),
            SurfaceRole.sidebar);

        Widget content;
        final switch (cast(Page) page)
        {
        case Page.rules:
            content = rulesPanel.build();
            break;
        case Page.chatSearch:
            content = chatPanel.build();
            break;
        case Page.traceSearch:
            content = tracePanel.build();
            break;
        case Page.tasks:
            content = Col(PageHeader("Agent Task List"), tasksPanel.build());
            break;
        case Page.extensions:
            content = extensionsPanel.build();
            break;
        case Page.settings:
            content = buildSettingsPage();
            break;
        }

        auto topBar = hintSurface(
            HStack(
                VectorIcon(&iconVibratoMark, 18),
                Label("Vibrato", LabelStyle.title3).margin(0),
                Spacer(),
                Btn("AI Config", () @trusted { showAIConfigDialog(repoPath); }, ButtonVariant.plain).margin(0),
                Btn("Context7", () @trusted { showContext7SubmitDialog(repoPath); }, ButtonVariant.plain).margin(0)
            ).spacing(8).paddingXY(12, 8).height(44f).alignItems(AlignItems.Center).width(Length.percent(100)),
            SurfaceRole.toolbar);

        Widget mainArea = page == Page.settings
            ? VStack(content).flexGrow(1).height(Length.percent(100)).clipContent(true).alignItems(AlignItems.Stretch)
            : ScrollArea_("vibrato-main",
                VStack(content).padding(16).width(Length.percent(100)).alignItems(AlignItems.Stretch), true)
                .flexGrow(1).height(Length.percent(100)).clipContent(true).alignItems(AlignItems.Stretch);
        auto body = HStack(sidebar, Separator(true), mainArea)
            .flexGrow(1).width(Length.percent(100)).clipContent(true).alignItems(AlignItems.Stretch);

        return VStack(topBar, Separator(), body)
            .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    }
}

private int runSelfTestOrShot(string screenshotPath) @trusted
{
    import dew.layout : layoutTree;
    import ui.host.headless : HeadlessHost;
    import std.stdio : writeln;

    auto hh = new HeadlessHost();
    hh.width = 1200;
    hh.height = 800;
    setUiHost(hh);
    setTextMeasure(&defaultTextMeasure);

    auto v = new VibratoApp();
    v.duiApp.init((ref UiBuilder ui) @trusted => v.build());
    v.duiApp.dew.resize(1200f, 800f);

    foreach (p; 0 .. 6)
    {
        v.page = p;
        v.duiApp.rebuild();
        fixIntrinsicSizes(v.duiApp.dew.ui.store, v.duiApp.dew.root);
        layoutTree(v.duiApp.dew.ui.store, v.duiApp.dew.root, 1200f, 800f);
        v.duiApp.frame(0);
        const svId = scrollAreaNodeId("vibrato-main");
        if (p != Page.settings)
        {
            assert(svId.valid, "Missing vibrato-main ScrollArea on page");
            assert(v.duiApp.dew.ui.store[svId].h > 200f, "Main content area collapsed on page!");
        }
        bool sawUni = false;
        bool sawSettings = false;
        foreach (ref n; v.duiApp.dew.ui.store.nodes)
        {
            if (n.focusKey == "nav:uniconfig") sawUni = true;
            if (n.focusKey == "nav:settings") sawSettings = true;
        }
        assert(!sawUni, "UniConfig must NOT appear in Vibrato main sidebar");
        assert(sawSettings, "Settings must be pinned in Vibrato bottom-left sidebar");
        writeln("ok vibrato page ", p, " mainH=", svId.valid ? v.duiApp.dew.ui.store[svId].h : 0f);
    }

    // Verify clicking each sidebar nav row selects its OWN page (not Settings!)
    v.page = Page.settings;
    v.duiApp.rebuild();
    fixIntrinsicSizes(v.duiApp.dew.ui.store, v.duiApp.dew.root);
    layoutTree(v.duiApp.dew.ui.store, v.duiApp.dew.root, 1200f, 800f);
    string[5] expectKeys = ["nav:rules", "nav:chat", "nav:trace", "nav:tasks", "nav:extensions"];
    foreach (idx, key; expectKeys)
    {
        float tx = 0, ty = 0;
        bool found = false;
        foreach (ref n; v.duiApp.dew.ui.store.nodes)
        {
            if (n.focusKey == key)
            {
                tx = n.x + n.w * 0.5f;
                ty = n.y + n.h * 0.5f;
                found = true;
                break;
            }
        }
        assert(found, "Missing sidebar key " ~ key);
        v.duiApp.tap(tx, ty);
        assert(v.page == idx, "Clicking " ~ key ~ " selected wrong page!");
    }
    writeln("ok vibrato sidebar navigation verified");

    version (Windows)
    {
        if (screenshotPath.length)
        {
            import dew.screenshot : encodeRgbaToPng;
            import std.file : write;
            v.page = Page.rules;
            auto backend = new GdiBackend();
            v.duiApp.dew.backend = backend;
            v.duiApp.rebuild();
            fixIntrinsicSizes(v.duiApp.dew.ui.store, v.duiApp.dew.root);
            layoutTree(v.duiApp.dew.ui.store, v.duiApp.dew.root, 1200f, 800f);
            backend.clearColor = v.duiApp.theme.current.colors.windowBackground;
            v.duiApp.frame(0);
            ubyte[] rgba;
            uint pw, ph;
            if (backend.captureRgba(rgba, pw, ph))
                write(screenshotPath, encodeRgbaToPng(rgba, pw, ph));
            writeln("shot: ", screenshotPath);

            // Also capture Settings -> Icon History alongside the main screenshot.
            import std.path : dirName, baseName, stripExtension, buildPath;
            const iconShotPath = buildPath(dirName(screenshotPath), stripExtension(baseName(screenshotPath)) ~ "_icons.png");
            v.page = Page.settings;
            v.settingsTab = 4;
            v.duiApp.rebuild();
            fixIntrinsicSizes(v.duiApp.dew.ui.store, v.duiApp.dew.root);
            layoutTree(v.duiApp.dew.ui.store, v.duiApp.dew.root, 1200f, 800f);
            backend.clearColor = v.duiApp.theme.current.colors.windowBackground;
            v.duiApp.frame(0);
            if (backend.captureRgba(rgba, pw, ph))
                write(iconShotPath, encodeRgbaToPng(rgba, pw, ph));
            writeln("shot: ", iconShotPath);
        }
    }
    return 0;
}

int main(string[] args)
{
    string shotPath;
    bool selfTestMode = false;
    for (size_t i = 1; i < args.length; i++)
    {
        const a = args[i];
        if (a == "--version" || a == "-V")
        {
            import std.stdio : writeln;
            writeln("Vibrato ", vibratoVersion);
            return 0;
        }
        else if (a == "--self-test")
            selfTestMode = true;
        else if (a == "--screenshot" && i + 1 < args.length)
            shotPath = args[++i];
    }
    if (selfTestMode || shotPath.length)
        return runSelfTestOrShot(shotPath);
    version (Windows)
    {
        auto singleGuard = acquireVibratoSingleInstance();
        if (singleGuard.alreadyRunning)
            return 0;
        scope (exit)
            singleGuard.release();

        auto v = new VibratoApp();
        v.duiApp.init((ref UiBuilder ui) @trusted => v.build());
        v.host = new Win32Host(&v.duiApp);
        v.host.onKeyPre = (KeyEvent ev) @trusted {
            if (v.page == Page.settings)
                return handleSettingsHotkeys(ev, v.settingsShell, (string fk) @safe {
                    foreach (i, ref n; v.duiApp.dew.ui.store.nodes)
                        if (n.focusKey == fk)
                        {
                            v.duiApp.dew.focus(NodeId(cast(uint) i), true);
                            return;
                        }
                });
            return false;
        };
        v.host.onCustomMessage = (uint msg, size_t wp, ptrdiff_t lp) @trusted {
            return v.themeSync !is null && v.themeSync.handleWin32Message(msg, wp, lp);
        };
        v.host.onThemeAnimationState = (bool anim) @trusted {
            if (v.themeSync !is null)
                v.themeSync.updateAnimationState(anim);
        };
        v.host.onSystemTheme = (bool dark) @trusted {
            if (v.themeSync !is null && v.themeSync.store.global.mode == ThemeSyncMode.system)
                v.themeSync.handleWin32Message(0x001A);
        };
        if (!v.host.create("Vibrato", 1200, 800, WindowChromeMode.native_))
            return 1;
        if (v.themeSync !is null)
            v.themeSync.attachWindow(cast(void*) v.host.hwnd);
        v.host.themeChanged(v.isDark);
        v.host.syncWindowBackground(v.duiApp.theme.current.colors.windowBackground);
        v.host.show();
        if (v.pendingWhatsNew)
            v.presentWhatsNewWindow();
        signalAppReadyFromArgs(args);
        return v.host.run();
    }
    else
    {
        return 0;
    }
}

module app;

import app_essentials;
import dui;
import dui.icons_lucide;
import dui.updates_diagnostics;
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
import modules.control_plane.tasks_panel : TasksPanel;
import modules.services.ai_config_dialog : showAIConfigDialog;
import modules.services.context7_submit_dialog : showContext7SubmitDialog;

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
    tasks,
    extensions,
    settings,
}

immutable string[] pageLabels = [
    "Rules", "Chat Search", "Task list", "Extensions", "Settings",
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
}

class VibratoApp
{
    DuiApp duiApp;
    size_t page = Page.rules;
    size_t settingsTab = 0; // 0=General, 1=Updates & Diagnostics, 2=What's new, 3=Icon History
    bool isDark = true;
    string dataRootPath;
    string settingsPath;
    string repoPath;
    VibratoSettings settings;
    AppEssentials essentials;

    RulesEditorPanel rulesPanel;
    ChatSearchPanel chatPanel;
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

        auto catalogPath = buildPath(dataRootPath, "extensions", "catalog.json");
        rulesPanel = new RulesEditorPanel(catalogPath, repoPath);
        rulesPanel.setRepo(repoPath);
        chatPanel = new ChatSearchPanel();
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
            page = Page.settings;
            settingsTab = 2;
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
        bi.appName = "DevCentr Vibrato";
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

    void toggleTheme() @trusted
    {
        isDark = !isDark;
        duiApp.theme.reset(isDark ? ThemeMode.dark : ThemeMode.light);
        version (Windows)
        {
            if (host !is null)
                host.themeChanged(isDark);
        }
        duiApp.requestRebuild();
    }

    private Widget buildSettingsPage() @trusted
    {
        const(char)[][] tabs = ["General", "Updates & Diagnostics", "What's new", "Icon History"];
        Widget body;
        if (settingsTab == 0)
        {
            body = Col(
                Card(
                    Label("Workspace Settings", LabelStyle.title3),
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
                    }),
                    Row(
                        IconLabelButton(&appIconUniConfig, "Open in UniConfig…", () @trusted {
                            if (!openWithUniConfig(settingsPath))
                                openUniConfigHome();
                        }, ButtonVariant.bordered)
                    )
                )
            ).spacing(12);
        }
        else if (settingsTab == 1)
        {
            auto snap = essentials !is null ? essentials.snapshot() : UpdatesDiagnosticsSnapshot.init;
            body = Col(
                Card(
                    Label("Version & Updates", LabelStyle.title3),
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
                    Label("Debug Information", LabelStyle.title3),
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
                    Label("Application Logs", LabelStyle.title3),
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
        else if (settingsTab == 2)
        {
            Widget[] relCards;
            foreach (ref rel; vibratoChangelogReleases)
            {
                relCards ~= hintSurface(
                    VStack(
                        HStack(
                            VectorIcon(lucideSparkles(), 16),
                            Label("DevCentr Vibrato " ~ rel.version_, LabelStyle.caption)
                        ).spacing(6).alignItems(AlignItems.Center),
                        Label("What's new in " ~ rel.version_, LabelStyle.title2),
                        Muted(rel.summary)
                    ).spacing(6).padding(16).width(Length.percent(100)).alignItems(AlignItems.Start),
                    SurfaceRole.alertInfo, true, 10
                );
                foreach (ref item; rel.items)
                {
                    const(IconGlyph)* ic = item.icon == "settings" ? lucideSettings()
                        : item.icon == "layers" ? lucideLayers() : lucideSparkles();
                    Widget[] itemRight = [
                        Label(item.title, LabelStyle.headline),
                        Muted(item.body),
                    ];
                    if (item.settingTarget.length)
                    {
                        const target = item.settingTarget;
                        itemRight ~= Btn(item.actionLabel.length ? item.actionLabel : "Open this setting", () @trusted {
                            settingsTab = target == "updates" ? 1 : 0;
                            duiApp.requestRebuild();
                        }, ButtonVariant.bordered);
                    }
                    relCards ~= Card(
                        HStack(
                            hintSurface(VStack(VectorIcon(ic, 20)).padding(8).alignItems(AlignItems.Center),
                                SurfaceRole.muted, false, 8),
                            VStack(itemRight).spacing(4).flexGrow(1).alignItems(AlignItems.Start)
                        ).spacing(12).alignItems(AlignItems.Start).width(Length.percent(100))
                    );
                }
                const notesUrl = rel.fullNotesUrl;
                relCards ~= Row(
                    IconLabelButton(lucideExternalLink(), "Read the full release notes on " ~ rel.fullNotesHost,
                        () @trusted { openUrlInBrowser(notesUrl); }, ButtonVariant.plain)
                );
            }
            body = Col(relCards).spacing(10);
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
                IconLayer(IconColorSlot.custom, true, 0f, true, ColorRgba(0x0F, 0x17, 0x2A, 255), [
                    IconPrim.rect(0f, 0f, 48f, 48f, 11f),
                ]),
                IconLayer(IconColorSlot.custom, false, 4.5f, true, ColorRgba(0xE8, 0xEE, 0xF7, 255), [
                    IconPrim.moveTo(5.8f, 11.2f),
                    IconPrim.cubicTo(11f, 0f, 16f, 42.1f, 24f, 42.1f),
                    IconPrim.cubicTo(32f, 42.1f, 37f, 0f, 42.2f, 11.2f),
                ]),
            ]);
            body = Col(
                Card(
                    Label("Icon History", LabelStyle.title3),
                    Muted("Archived previous icon assets live in app/assets/icons/history/ in case you want to compare or revert."),
                    HStack(
                        Card(
                            VectorIcon(&iconVibratoOriginal, 84),
                            Label("Current (original restored)", LabelStyle.headline),
                            Muted("Symmetric 1.25-period trough-centered sine wave.")
                        ).width(240),
                        Card(
                            VectorIcon(&iconVibratoUpgraded, 84),
                            Label("Previous (v0.4.0 upgrade, archived)", LabelStyle.headline),
                            Muted("Asymmetric expressive sine wave tile from the v0.4.0 upgrade.")
                        ).width(240)
                    ).spacing(12).alignItems(AlignItems.Start)
                )
            ).spacing(12);
        }
        return Col(
            PageHeader("Settings", "DevCentr Vibrato v" ~ vibratoVersion),
            Chips(tabs, settingsTab, (size_t i) @trusted { settingsTab = i; duiApp.requestRebuild(); }),
            body
        ).spacing(12);
    }

    Widget build() @trusted
    {
        beginKitBuild(duiApp.theme.current, uiViewportWidth() - 260f);
        static immutable const(IconGlyph)*[5] navIcons = [
            &iconRules,
            &iconAnalysis,
            &iconTasks,
            &iconExtensions,
            &iconSettingsCog,
        ];
        Widget[] navItems;
        foreach (i, lbl; pageLabels)
        {
            const idx = i;
            auto row = HStack(
                VectorIcon(navIcons[i], 16),
                Label(lbl, page == idx ? LabelStyle.headline : LabelStyle.secondary).flexGrow(1)
            ).spacing(8).paddingXY(8, 6).alignItems(AlignItems.Center)
                .width(Length.percent(100)).focusable()
                .onClick(() @trusted { page = idx; duiApp.requestRebuild(); });
            navItems ~= hintSurface(row, page == idx ? SurfaceRole.listRowSelected : SurfaceRole.listRow, false, 6);
        }
        auto sidebarFooter = VStack(
            Separator(),
            hintSurface(
                HStack(
                    VectorIcon(&appIconUniConfig, 16),
                    Label("UniConfig", LabelStyle.secondary).flexGrow(1),
                    VectorIcon(lucideExternalLink(), 13)
                ).spacing(8).paddingXY(8, 6).alignItems(AlignItems.Center)
                    .width(Length.percent(100)).focusable()
                    .onClick(() @trusted { openUniConfigHome(); }),
                SurfaceRole.listRow, false, 6
            )
        ).spacing(4).width(Length.percent(100)).alignItems(AlignItems.Stretch);

        auto sidebar = hintSurface(
            VStack(
                VStack(navItems).spacing(4).flexGrow(1).alignItems(AlignItems.Stretch),
                sidebarFooter
            ).spacing(6).padding(10).width(210f).height(Length.percent(100)).alignItems(AlignItems.Stretch),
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
                Label("DevCentr Vibrato", LabelStyle.title3),
                Spacer(),
                Btn("AI Config", () @trusted { showAIConfigDialog(repoPath); }, ButtonVariant.plain),
                Btn("Context7", () @trusted { showContext7SubmitDialog(repoPath); }, ButtonVariant.plain),
                ThemeToggleButton(isDark, () @trusted { toggleTheme(); }),
                VectorIconButton(lucideSettings(), () @trusted { page = Page.settings; duiApp.requestRebuild(); },
                    ButtonVariant.plain, false, 30, 16)
            ).spacing(8).paddingXY(12, 8).height(44f).alignItems(AlignItems.Center).width(Length.percent(100)),
            SurfaceRole.toolbar);

        auto mainArea = ScrollBox("vibrato-main", 0, VStack(content).padding(16).alignItems(AlignItems.Stretch))
            .flexGrow(1).alignItems(AlignItems.Stretch);
        auto body = HStack(sidebar, Separator(false), mainArea)
            .flexGrow(1).width(Length.percent(100)).alignItems(AlignItems.Stretch);

        return VStack(topBar, Separator(), body)
            .width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    }
}

int main(string[] args)
{
    foreach (a; args[1 .. $])
    {
        if (a == "--version" || a == "-V")
        {
            import std.stdio : writeln;
            writeln("DevCentr Vibrato ", vibratoVersion);
            return 0;
        }
    }
    version (Windows)
    {
        auto v = new VibratoApp();
        v.duiApp.init((ref UiBuilder ui) @trusted => v.build());
        v.duiApp.theme.reset(ThemeMode.dark);
        v.host = new Win32Host(&v.duiApp);
        if (!v.host.create("DevCentr Vibrato", 1200, 800, WindowChromeMode.native_))
            return 1;
        v.host.themeChanged(v.isDark);
        v.host.show();
        return v.host.run();
    }
    else
    {
        return 0;
    }
}

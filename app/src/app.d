module app;

import dui;
import ui.kit;
import ui.context;
import ui.icons;
import ui.modal;
import modules.infra.logging;
import modules.rules_editor.panel : RulesEditorPanel, ExtensionsStorePanel;
import modules.chat_search.panel : ChatSearchPanel;
import modules.control_plane.tasks_panel : TasksPanel;
import modules.services.ai_config_dialog : showAIConfigDialog;
import modules.services.context7_submit_dialog : showContext7SubmitDialog;

import std.file : getcwd, mkdirRecurse;
import std.path : buildPath;
import std.process : environment;

version (Windows)
    import ui.host.win32;

enum Page : size_t
{
    rules,
    chatSearch,
    tasks,
    extensions,
}

immutable string[] pageLabels = [
    "Rules", "Chat Search", "Task list", "Extensions",
];

class VibratoApp
{
    DuiApp duiApp;
    size_t page = Page.rules;
    bool isDark = true;
    string dataRootPath;
    string repoPath;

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
        repoPath = getcwd();

        auto catalogPath = buildPath(dataRootPath, "extensions", "catalog.json");
        rulesPanel = new RulesEditorPanel(catalogPath, repoPath);
        rulesPanel.setRepo(repoPath);
        chatPanel = new ChatSearchPanel();
        tasksPanel = new TasksPanel();
        extensionsPanel = new ExtensionsStorePanel(catalogPath);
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

    Widget build() @trusted
    {
        Widget[] navItems;
        foreach (i, lbl; pageLabels)
        {
            const idx = i;
            navItems ~= ClickRow(Label(lbl, page == idx ? LabelStyle.headline : LabelStyle.body),
                page == idx, () @trusted { page = idx; duiApp.requestRebuild(); }, 10, 8, 8, 6);
        }
        auto sidebar = hintSurface(
            VStack(navItems).spacing(4).padding(10).width(210f).alignItems(AlignItems.Stretch),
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
        }

        auto topBar = hintSurface(
            HStack(
                VectorIcon(&iconVibratoMark, 18),
                Label("DevCentr Vibrato", LabelStyle.title3),
                Spacer(),
                Btn("AI Config", () @trusted { showAIConfigDialog(repoPath); }, ButtonVariant.plain),
                Btn("Context7", () @trusted { showContext7SubmitDialog(repoPath); }, ButtonVariant.plain),
                ThemeToggleButton(isDark, () @trusted { toggleTheme(); })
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
        if (a == "--version")
        {
            import std.stdio : writeln;
            writeln("DevCentr Vibrato 0.4.0");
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
/// Rules editor: source on the left, installed templates on the right.
module modules.rules_editor.panel;

import dui;
import ui.kit;
import ui.context;
import std.algorithm : canFind, sort;
import std.conv : to;
import std.file : exists;

import modules.extensions_catalog.catalog;
import modules.infra.ui : openUrlInBrowser;
import modules.repo_tools.hallmark_toolbar : showEditorSelectorDialog;
import modules.rules_editor.layers;

class RulesEditorPanel
{
    ExtensionEntry[] _installed;
    string _catalogPath;
    string _codeRoot;
    size_t _selected = size_t.max;
    string _source;
    string _status;
    bool _layersMode;
    string _repoPath;
    RuleLayer[] _layers;
    size_t _layerIndex;
    string _openPath;
    string _layerStatus;

    this(string catalogPath, string codeRoot)
    {
        _catalogPath = catalogPath;
        _codeRoot = codeRoot;
        reload();
    }

    void reload()
    {
        _installed = loadOrSeed(_catalogPath);
        if (_installed.length)
            showIndex(0);
        else
        {
            _selected = size_t.max;
            _source = "No templates yet. Install more templates to add a link.";
        }
    }

    void showIndex(size_t idx)
    {
        if (idx >= _installed.length)
            return;
        _selected = idx;
        auto e = _installed[idx];
        string body = readLocalTemplate(_codeRoot, e);
        if (body.length == 0)
        {
            body = "The catalog stores a link, not a copy of this template.\n\n"
                ~ e.install.pointer ~ "\n\n"
                ~ "Open the template file to read it on GitHub. "
                ~ "If the agent-rules clone is in your code hive, this window shows that file.";
        }
        _source = body;
    }

    void setRepo(string repoPath)
    {
        if (repoPath == _repoPath && _layers.length)
            return;
        _repoPath = repoPath;
        _layers = resolveRuleLayers(_codeRoot, _repoPath);
        if (_layerIndex >= _layers.length)
            _layerIndex = 0;
        _openPath = "";
    }

    Widget build() @trusted
    {
        auto modes = Chips(["Templates", "Layers"], _layersMode ? 1 : 0, (size_t i) @trusted {
            _layersMode = i == 1;
            uiRebuild();
        });
        auto body = _layersMode ? buildLayers() : buildTemplates();
        return Col(modes, body).spacing(12);
    }

    Widget buildTemplates() @trusted
    {
        const wide = contentWidth() >= 900;
        auto editor = Col(PageHeader("Rules editor",
            "Templates on this computer are links to files in their repositories. Select one to read the source."),
            CodeBlock(_source, 600),
            Row(Btn("Open the template file", () @trusted {
                if (_selected < _installed.length)
                    openUrlInBrowser(_installed[_selected].install.pointer);
            }))).spacing(10);

        Widget[] side = [Label("Templates on this computer", LabelStyle.headline)];
        foreach (i, e; _installed)
        {
            const idx = i;
            side ~= TextRow(e.name, _selected == i, () @trusted { showIndex(idx); uiRebuild(); });
        }
        if (_selected < _installed.length)
        {
            auto e = _installed[_selected];
            side ~= Muted(e.description, wide ? 280 : contentWidth() - 40);
            side ~= Muted("Link: " ~ e.install.pointer, wide ? 280 : contentWidth() - 40);
        }
        if (_status.length)
            side ~= Muted(_status, wide ? 280 : contentWidth() - 40);
        side ~= PrimaryBtn("Install more templates", () @trusted {
            openUrlInBrowser(onlineStoreUrl);
            _status = "Opened the extensions store in your browser. Rules templates are one section of that store.";
            uiRebuild();
        });
        auto sideCard = Card(side);
        if (wide)
            return HStack(VStack(editor).flexGrow(1).alignItems(AlignItems.Stretch),
                VStack(sideCard).width(320).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(editor, sideCard);
    }

    Widget buildLayers() @trusted
    {
        if (!_layers.length)
            _layers = resolveRuleLayers(_codeRoot, _repoPath);
        const wide = contentWidth() >= 900;
        string repoLine = _repoPath.length ? _repoPath : "No repository selected. The stack rows that need one stay empty.";
        RuleLayer layer;
        if (_layerIndex < _layers.length)
            layer = _layers[_layerIndex];
        string shownPath = _openPath.length ? _openPath : layer.path;
        string body = layer.present && shownPath.length && existsFile(shownPath) ? readTextFile(shownPath) : layer.detail;
        auto editor = Col(PageHeader("Rule layers",
            "Three rows are the stack, in the order they are applied. Org wins over Portable. Project only adds. The other rows are not ranks above that stack."),
            Muted(repoLine),
            Label(layer.title ~ " — " ~ layer.place, LabelStyle.headline),
            Muted(layer.detail),
            shownPath.length ? Muted(shownPath) : Muted("No file for this row."),
            CodeBlock(body, 400),
            Row(Btn("Edit in your editor", () @trusted {
                if (_layerIndex >= _layers.length)
                    return;
                auto current = _layers[_layerIndex];
                if (_openPath.length)
                {
                    showEditorSelectorDialog(_openPath);
                    return;
                }
                if (!current.present && current.canCreate)
                {
                    _layerStatus = createLayerFile(current);
                    _layers = resolveRuleLayers(_codeRoot, _repoPath);
                    if (_layerIndex < _layers.length && _layers[_layerIndex].present)
                        showEditorSelectorDialog(_layers[_layerIndex].path);
                    uiRebuild();
                    return;
                }
                if (!current.present)
                {
                    _layerStatus = "This row has no file to open.";
                    uiRebuild();
                    return;
                }
                showEditorSelectorDialog(current.path);
            }), Btn("Reload", () @trusted {
                _layers = resolveRuleLayers(_codeRoot, _repoPath);
                _openPath = "";
                _layerStatus = "Reloaded.";
                uiRebuild();
            }))).spacing(10);

        Widget[] side = [Label("Order applied", LabelStyle.headline)];
        foreach (i, row; _layers)
        {
            const idx = i;
            string mark = row.present ? "" : " (no file)";
            side ~= TextRow(row.title ~ mark, _layerIndex == i && !_openPath.length, () @trusted {
                _layerIndex = idx;
                _openPath = "";
                _layerStatus = "";
                uiRebuild();
            });
            appendPages(side, idx, row.pages, 1);
        }
        if (_layerStatus.length)
            side ~= Muted(_layerStatus, wide ? 280 : contentWidth() - 40);
        auto sideCard = Card(side);
        if (wide)
            return HStack(VStack(editor).flexGrow(1).alignItems(AlignItems.Stretch),
                VStack(sideCard).width(320).alignItems(AlignItems.Stretch))
                .spacing(16).alignItems(AlignItems.Start).width(Length.percent(100));
        return Col(editor, sideCard);
    }

    void appendPages(ref Widget[] side, size_t layerIndex, RulePage[] pages, int depth)
    {
        string indent;
        foreach (_; 0 .. depth)
            indent ~= "· ";
        foreach (page; pages)
        {
            auto path = page.path;
            auto label = indent ~ page.label;
            side ~= TextRow(label, _openPath == path, () @trusted {
                _layerIndex = layerIndex;
                _openPath = path;
                _layerStatus = "";
                uiRebuild();
            });
            appendPages(side, layerIndex, page.children, depth + 1);
        }
    }
}

bool existsFile(string path)
{
    import std.file : exists, isFile;
    return path.length > 0 && exists(path) && isFile(path);
}

string readTextFile(string path)
{
    import std.file : readText;
    try
        return readText(path);
    catch (Exception)
        return "";
}

class ExtensionsStorePanel
{
    State!string _search;
    size_t _kindIndex;
    string[] _kinds;
    ExtensionEntry[] _shown;
    size_t _selected = size_t.max;
    string _catalogPath;
    string _status;

    this(string catalogPath)
    {
        _catalogPath = catalogPath;
        _kinds = ["all", "rules-template"];
        foreach (e; publishedCatalog())
            if (!_kinds.canFind(e.type))
                _kinds ~= e.type;
        _kindIndex = 1; // rules-template (the old default filter)
        refresh();
    }

    void refresh()
    {
        string kind = _kindIndex < _kinds.length ? _kinds[_kindIndex] : "all";
        _shown = filterEntries(publishedCatalog(), kind, _search.value);
        if (_selected >= _shown.length)
            _selected = size_t.max;
    }

    Widget build() @trusted
    {
        refresh();
        Widget[] kids = [PageHeader("Extensions store",
            "Browse extensions. Rules templates are one kind. Install saves a link on this computer. The template text stays in its repository."),
            Field(&_search, "Search extensions…"),
            Chips(cast(const(char)[][]) _kinds, _kindIndex, (size_t i) @trusted { _kindIndex = i; _selected = size_t.max; uiRebuild(); })];
        Widget[] rows;
        foreach (i, e; _shown)
        {
            const idx = i;
            rows ~= ClickRow(HStack(Label(e.name, LabelStyle.headline), Badge(e.type, BadgeVariant.outline))
                .spacing(8).alignItems(AlignItems.Center), _selected == i, () @trusted { _selected = idx; uiRebuild(); });
        }
        kids ~= rows.length ? LongCol(rows, 2) : Muted("No extensions match that search.");
        if (_selected < _shown.length && _shown[_selected].description.length)
            kids ~= Card(Label(_shown[_selected].name, LabelStyle.title3), Muted(_shown[_selected].description));
        kids ~= Muted(_status.length ? _status : to!string(_shown.length) ~ " shown. Install saves the link only.");
        kids ~= Actions(Act("Install template", () @trusted {
            if (_selected >= _shown.length)
            {
                _status = "Select a template first.";
                uiRebuild();
                return;
            }
            string msg;
            installPointer(_catalogPath, _shown[_selected], msg);
            _status = msg;
            uiRebuild();
        }, ButtonVariant.accent), Act("Open the store in your browser", () @trusted { openUrlInBrowser(onlineStoreUrl); }));
        return Col(kids).spacing(10);
    }
}

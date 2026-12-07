/**
 * Reusable Font Preview & Comparison Lab for DevCentr apps.
 *
 * Lets developers compare UI and monospace typefaces side-by-side in the real
 * native font renderer, adjust size/weight, inspect glyph disambiguation
 * (`0O 1lI 8B`), and jump to external font warehouses or Scriptbook installers.
 */
module modules.appearance.font_preview;

import dui;
import ui.kit;
import ui.context;
import modules.appearance.fonts;
import modules.appearance.font_install;
import modules.appearance.settings;
import modules.infra.ui : openUrlInBrowser;
import std.conv : to;
import std.format : format;

struct FontCandidate
{
    string face;
    string category;
    string warehouseUrl;
    bool installableViaScriptbook;
}

static immutable FontCandidate[] defaultFontCandidates = [
    FontCandidate("Segoe UI Variable Text", "UI Sans", "https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/typography", false),
    FontCandidate("Segoe UI", "UI Sans", "https://learn.microsoft.com/en-us/typography/font-list/segoe-ui", false),
    FontCandidate(CODE_FONT_CASCADIA_MONO, "Monospace", "https://github.com/microsoft/cascadia-code", true),
    FontCandidate(CODE_FONT_JETBRAINS_MONO, "Monospace", "https://fonts.google.com/specimen/JetBrains+Mono", true),
    FontCandidate(CODE_FONT_FIRA_CODE, "Monospace", "https://fonts.google.com/specimen/Fira+Code", true),
    FontCandidate(CODE_FONT_IOSEVKA, "Monospace", "https://typeof.net/Iosevka/", true),
    FontCandidate(CODE_FONT_MONASPACE, "Monospace", "https://monaspace.githubnext.com/", true),
    FontCandidate("Consolas", "Monospace", "https://learn.microsoft.com/en-us/typography/font-list/consolas", false),
];

class FontPreviewPanel
{
    string dataRoot;
    State!string sampleText;
    State!float previewSize = State!float(15f);
    bool previewBold;
    size_t selectedIndex = 2; // Cascadia Mono
    bool[string] installedMap;
    bool probed;

    this(string dataRoot)
    {
        this.dataRoot = dataRoot;
        sampleText = "0O 1lI 8B {}[]() -> === !=  The quick brown fox jumps over the lazy dog.";
        refreshProbes();
    }

    void refreshProbes()
    {
        bool[string] res;
        runAsync("font-preview-probe", () {
            foreach (c; defaultFontCandidates)
            {
                if (c.installableViaScriptbook)
                    res[c.face] = isCodeFontInstalled(c.face);
                else
                    res[c.face] = true; // OS stock / check best-effort
            }
        }, (string err) {
            installedMap = res;
            probed = true;
        });
    }

    Widget build() @trusted
    {
        const w = contentWidth() - 48;
        const px = previewSize.value;
        const active = defaultFontCandidates[selectedIndex < defaultFontCandidates.length ? selectedIndex : 0];

        Widget[] controls = [
            PageHeader("Font Preview & Comparison",
                "Compare installed UI and monospace fonts directly in Vibrato's native ClearType renderer, or browse external warehouses."),
            Card(
                Label("Preview Controls", LabelStyle.headline),
                Field(&sampleText, "Type sample text to compare across fonts…"),
                WideRow(
                    Label(format("Size: %.0f px", px), LabelStyle.secondary),
                    Btn("−", () @trusted {
                        if (previewSize.value > 11f)
                            previewSize = previewSize.value - 1f;
                    }),
                    Btn("+", () @trusted {
                        if (previewSize.value < 24f)
                            previewSize = previewSize.value + 1f;
                    }),
                    Toggle("Bold weight", previewBold, (bool on) @trusted {
                        previewBold = on;
                        uiRebuild();
                    }),
                    Spacer(),
                    Btn("Browse Google Fonts", () @trusted { openUrlInBrowser("https://fonts.google.com/?category=Monospace"); }),
                    Btn("Browse Nerd Fonts", () @trusted { openUrlInBrowser("https://www.nerdfonts.com/font-downloads"); })
                )
            ),
        ];

        Widget[] cards;
        foreach (i, cand; defaultFontCandidates)
        {
            const idx = i;
            const inst = !probed || installedMap.get(cand.face, false);
            const selected = i == selectedIndex;
            auto previewLine = Text(sampleText.value.length ? sampleText.value : FONT_PREVIEW_PANGRAM)
                .fontSize(px)
                .bold(previewBold)
                .fontFamily(cand.face)
                .wrap(true);
            auto codeSample = Text("fn render(x: f32) -> bool => x != 0 && x <= 1024; // 0O 1lI")
                .fontSize(px > 13f ? px - 1f : 12f)
                .bold(false)
                .fontFamily(cand.face)
                .wrap(true);

            Act[] acts = [
                Act(selected ? "Selected" : "Compare / Select", () @trusted {
                    selectedIndex = idx;
                    uiRebuild();
                }, selected ? ButtonVariant.accent : ButtonVariant.secondary),
                Act("Warehouse Page", () @trusted { openUrlInBrowser(cand.warehouseUrl); }),
            ];
            if (cand.installableViaScriptbook && !inst)
            {
                const faceName = cand.face;
                acts ~= Act("Install via Scriptbook", () @trusted {
                    auto r = launchFontInstall(faceName, dataRoot);
                    uiMessage(r.ok ? "Font Install" : "Install Unavailable", r.message);
                }, ButtonVariant.bordered);
            }

            cards ~= hintSurface(
                VStack(
                    WideRow(
                        Label(cand.face, LabelStyle.headline),
                        Badge(cand.category, BadgeVariant.secondary),
                        inst ? Badge("Installed", BadgeVariant.accent) : Badge("Not installed", BadgeVariant.outline),
                        Spacer()
                    ),
                    hintSurface(VStack(previewLine, codeSample).spacing(4).padding(10)
                        .width(Length.percent(100)).alignItems(AlignItems.Stretch), SurfaceRole.muted, true),
                    Actions(acts)
                ).spacing(8).padding(12).width(Length.percent(100)).alignItems(AlignItems.Stretch),
                selected ? SurfaceRole.highlightTarget : SurfaceRole.card, true);
        }

        return Col(controls ~ [LongCol(cards, 10)]).spacing(12);
    }
}

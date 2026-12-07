/**
 * Chrome icons for Vibrato.
 *
 * Canonical vectors live under `assets/icons/` as Themed SVG (source SVG +
 * `*.theme.json` with light/dark/extended presets and CSS custom-property
 * defaults). Native DUI/Dew does not inherit host CSS vars yet, so chrome
 * buttons use compact geometric glyphs here and switch with the app theme.
 * Bake `fixed` / `paired-fixed` outputs with `@devcentr/themed-svg` when a
 * raster or path renderer is wired; keep motion in CSS `@keyframes` inside
 * the source SVG (SMIL is out of scope for the themed-svg security model).
 */
module ui.icons;

import dui;
import ui.kit;

/// Toolbar / status icons that are not page-nav entries.
enum ChromeIcon
{
    sun,
    moon,
    settings,
    tasks,
    update,
    home,
}

/// Glyph for a sidebar page index (order matches `Page` / `pageLabels` in app.d).
string pageGlyph(size_t pageIndex) @safe pure nothrow
{
    static immutable string[] glyphs = [
        "⌂", // home
        "▤", // browse
        "◈", // project
        "⚒", // tools
        "⇉", // workflows
        "⧉", // infra
        "+", // install
        "◎", // advisor
        "▦", // wsl
        "✦", // flutter
        "☑", // tasks
        "☰", // rules
        "▣", // extensions
        "⌁", // helpers
    ];
    if (pageIndex >= glyphs.length)
        return "•";
    return glyphs[pageIndex];
}

string chromeGlyph(ChromeIcon icon) @safe pure nothrow
{
    final switch (icon)
    {
    case ChromeIcon.sun:
        return "☀";
    case ChromeIcon.moon:
        return "☾";
    case ChromeIcon.settings:
        return "⚙";
    case ChromeIcon.tasks:
        return "☑";
    case ChromeIcon.update:
        return "↻";
    case ChromeIcon.home:
        return "⌂";
    }
}

/// Compact themed toolbar icon button.
Widget themedIconButton(ChromeIcon icon, ClickHandler onClick,
    ButtonVariant variant = ButtonVariant.plain, bool disabled = false) @safe
{
    return IconButton(chromeGlyph(icon), onClick, variant, disabled);
}

/// Sidebar row: glyph + label, full width, selected highlight.
Widget sidebarNavRow(size_t pageIndex, const(char)[] label, bool selected, ClickHandler onClick) @trusted
{
    auto row = HStack(
        Label(pageGlyph(pageIndex), LabelStyle.headline).width(22),
        Label(label, LabelStyle.secondary).flexGrow(1)
    ).spacing(8).padding(6).alignItems(AlignItems.Center)
        .width(Length.percent(100)).focusable().onClick(onClick);
    return hintSurface(row, selected ? SurfaceRole.listRowSelected : SurfaceRole.listRow, false, 6);
}

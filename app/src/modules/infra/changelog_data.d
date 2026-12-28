/// Structured in-app changelog highlights for Vibrato ("What's new").
module modules.infra.changelog_data;

struct ChangelogHighlight
{
    string icon; /// "sparkles" | "layers" | "settings" | "terminal" | "shield"
    string title;
    string body;
    string settingTarget; /// optional Settings section/item ID
    string actionLabel;   /// optional button label when settingTarget is set
}

struct ChangelogRelease
{
    string version_;
    string summary;
    string fullNotesHost;
    string fullNotesUrl;
    immutable(ChangelogHighlight)[] items;
}

static immutable ChangelogRelease[] vibratoChangelogReleases = [
    ChangelogRelease(
        "0.5.0",
        "Renamed to Vibrato throughout (removing legacy DevCentr Vibrato shortcut), added edgeless What's new launch window, CODE_ROOT-only hive lookup, and upgraded to DUI 0.7 / devcentr-ui v0.3.0 with GlassRegion support.",
        "GitHub",
        "https://github.com/dev-centr/vibrato/releases/tag/v0.5.0",
        [
            ChangelogHighlight(
                "sparkles",
                "Renamed to Vibrato",
                "Clean standalone naming across window title, UI, CLI, and Start Menu shortcut (Vibrato.lnk); upgrades remove the legacy DevCentr Vibrato.lnk shortcut."
            ),
            ChangelogHighlight(
                "settings",
                "Edgeless What's new window",
                "Release highlights now open in the edgeless launch window."
            ),
            ChangelogHighlight(
                "layers",
                "DUI 0.7 & Win32 rendering upgrades",
                "Upgraded to dui ~>0.7.0 and devcentr-ui v0.3.0 with synchronized ThemeMode, normalized Win32 raster policy, GlassRegion draw op support, and CODE_ROOT-only hive lookup."
            ),
        ]
    ),
    ChangelogRelease(
        "0.4.1",
        "Fixed sidebar navigation capture bug, blank main content viewport, bottom-left Settings placement, removed duplicate top-right Settings & sidebar UniConfig links, and wired frame-synced DevCentr theming.",
        "GitHub",
        "https://github.com/dev-centr/vibrato/releases/tag/v0.4.1",
        [
            ChangelogHighlight(
                "layers",
                "Working sidebar navigation & visible workspace",
                "Fixed the foreach closure bug that forced every sidebar click to open Settings, replaced the 0px ScrollBox with a full-height ScrollArea_, and switched to zero-jitter DUI 0.4.0 NavRow."
            ),
            ChangelogHighlight(
                "settings",
                "Frame-synced theme & bottom-left Settings",
                "Settings now lives solely at bottom-left with Open in UniConfig… inside Settings, paired with the shared icon+label ThemeSelector synchronized on the exact same VBlank frame as DevCentr Home.",
                "general",
                "Open this setting"
            ),
        ]
    ),
    ChangelogRelease(
        "0.4.0",
        "Vibrato now runs as its own focused AI and vibe-coding workspace, split cleanly from DevCentr Home.",
        "GitHub",
        "https://github.com/dev-centr/vibrato/releases/tag/v0.4.0",
        [
            ChangelogHighlight(
                "sparkles",
                "Standalone AI workspace",
                "Rules, Chat Search, Agent Tasks, Extensions, AI Config, and Context7 now live in their own fast desktop app with its own installer and update channel."
            ),
            ChangelogHighlight(
                "settings",
                "Updates, diagnostics, and logs",
                "Check for updates, copy redacted debug info, export a debug dump, and inspect rotating logs from Settings.",
                "updates",
                "Open this setting"
            ),
            ChangelogHighlight(
                "layers",
                "UniConfig integration",
                "Edit Vibrato settings in the built-in Settings window or jump straight out to UniConfig Config Panel using its own app icon.",
                "general",
                "Open this setting"
            ),
        ]
    ),
];

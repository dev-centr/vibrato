/// Structured in-app changelog highlights for DevCentr Vibrato ("What's new").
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

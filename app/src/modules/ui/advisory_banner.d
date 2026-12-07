module modules.ui.advisory_banner;

import dui;
import ui.kit;
import modules.infra.ui : openUrlInBrowser;

/// Short top-of-page advisory with optional Learn more URL (Toolchain Management, etc.).
Widget AdvisoryBanner(string message, string learnMoreUrl = null, bool warnTint = true) @trusted
{
    Widget[] kids = [VStack(Muted(message, wrapInPane(contentWidth(), 160f))).flexGrow(1).alignItems(AlignItems.Stretch)];
    if (learnMoreUrl.length > 0)
        kids ~= Btn("Learn more", () @trusted { openUrlInBrowser(learnMoreUrl); });
    return hintSurface(HStack(kids).spacing(12).padding(10).alignItems(AlignItems.Center).width(Length.percent(100)),
        warnTint ? SurfaceRole.alertWarning : SurfaceRole.alertInfo, true);
}

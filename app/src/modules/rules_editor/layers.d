/// Which rule files apply, in the order the stack is applied.
module modules.rules_editor.layers;

import std.file : exists, isFile, mkdirRecurse, readText, write;
import std.path : buildNormalizedPath, buildPath, dirName, pathSplitter, relativePath;
import std.process : environment;
import std.string : indexOf;

struct RuleLayer
{
    string id;
    string title;
    /// Where this row sits. The stack is three rows. Later stack rows win, except Project, which only adds.
    string place;
    string detail;
    string path;
    bool present;
    bool canCreate;
    string stub;
}

/// Layers for `repoPath` under `codeRoot`. An empty `repoPath` still returns the rows that do not need a repository.
RuleLayer[] resolveRuleLayers(string codeRoot, string repoPath)
{
    auto place = locateRepo(codeRoot, repoPath);
    string rulesRoot = buildPath(codeRoot, "github.com", "dev-centr", "agent-rules");
    string portable = buildPath(rulesRoot, "user.md");
    string house = buildPath(rulesRoot, "general", "creator.md");
    string catalog = buildPath(rulesRoot, "skills", "CATALOG.md");
    string orgPath;
    bool adopted;
    if (place.owner.length && place.host.length)
    {
        orgPath = buildPath(codeRoot, place.host, place.owner, "agent-rules", "AGENTS.md");
        adopted = fileContains(orgPath, "house format default");
    }
    string projectPath = repoPath.length ? buildPath(repoPath, "AGENTS.md") : "";
    string personal = personalRulesPath(codeRoot, portable);
    string product = buildPath(codeRoot, "github.com", "dev-centr", "devcentr-agent-rules", "AGENTS.md");

    RuleLayer[] layers;
    layers ~= fileLayer("portable", "Portable",
        "Stack 1 of 3. Applied first. This is the baseline.",
        "user.md plus general/*. Everyone who uses the template gets this, including someone who has not adopted the house format.",
        portable, false, "");
    layers ~= fileLayer("org", "Org",
        "Stack 2 of 3. Wins over Portable where they disagree.",
        place.owner.length
            ? "Overlay for " ~ place.owner ~ ". One org. A satellite keeps its own copy."
            : "Select a repository. The org row is that repository's owner, not every org on the machine.",
        orgPath, false, "");
    layers ~= fileLayer("project", "Project",
        "Stack 3 of 3. Adds facts about this repository. It does not override Org.",
        repoPath.length
            ? "AGENTS.md in the repository you have open."
            : "Select a repository to see its AGENTS.md. You can still read the other rows.",
        projectPath, repoPath.length > 0, "# Project rules\n\nFacts about this repository. Do not contradict the org layer.\n");
    layers ~= fileLayer("house", "House",
        "Not a rank. A section inside the portable tree, used only when this org adopts it.",
        adopted
            ? "This org's overlay adopts the house format default."
            : (place.owner.length
                ? "This org's overlay does not adopt the house format default."
                : "Select a repository to see whether its org adopts the house section."),
        house, false, "");
    layers ~= fileLayer("personal", "Personal",
        "Not a rank above the stack. A fork's deltas for one person.",
        personal.length
            ? "A user.md that is not the shared template."
            : "No separate personal rules file was found beside the shared user.md.",
        personal, false, "");
    layers ~= fileLayer("machine", "Machine",
        "Not in the stack. This workstation. It does not override org policy.",
        "machine.md at the code hive root. It is not committed.",
        buildPath(codeRoot, "machine.md"), false, "");
    layers ~= fileLayer("harness", "Harness",
        "Not in the stack. This runtime. It does not override org policy.",
        "harness.md at the code hive root. It is not committed.",
        buildPath(codeRoot, "harness.md"), false, "");
    layers ~= fileLayer("product", "Product",
        "Not loaded while you edit a repository. Used when the app acts for the user.",
        "devcentr-agent-rules, when that repository is present.",
        product, false, "");
    layers ~= fileLayer("skills", "Skills",
        "Not a precedence layer. Loaded when a task names one.",
        "Catalog of skill bodies. Opening it is not the same as loading every skill.",
        catalog, false, "");
    return layers;
}

string readLayerText(const RuleLayer layer)
{
    if (!layer.present)
        return "";
    try
        return readText(layer.path);
    catch (Exception)
        return "";
}

string createLayerFile(RuleLayer layer)
{
    if (!layer.canCreate || layer.path.length == 0)
        return "This layer has no file to create.";
    if (exists(layer.path))
        return "The file is already there.";
    try
    {
        mkdirRecurse(dirName(layer.path));
        write(layer.path, layer.stub);
    }
    catch (Exception e)
        return e.msg;
    return "Created " ~ layer.path;
}

private RuleLayer fileLayer(string id, string title, string place, string detail, string path, bool canCreate, string stub)
{
    RuleLayer layer;
    layer.id = id;
    layer.title = title;
    layer.place = place;
    layer.detail = detail;
    layer.path = path;
    layer.present = path.length > 0 && exists(path) && isFile(path);
    layer.canCreate = canCreate && !layer.present;
    layer.stub = stub;
    return layer;
}

private struct RepoPlace
{
    string host;
    string owner;
}

private RepoPlace locateRepo(string codeRoot, string repoPath)
{
    RepoPlace place;
    if (codeRoot.length == 0 || repoPath.length == 0)
        return place;
    string rel = relativePath(buildNormalizedPath(repoPath), buildNormalizedPath(codeRoot));
    if (rel.length == 0 || rel[0] == '.')
        return place;
    string[] parts;
    foreach (part; pathSplitter(rel))
        parts ~= part;
    if (parts.length >= 2)
    {
        place.host = parts[0];
        place.owner = parts[1];
    }
    return place;
}

private string personalRulesPath(string codeRoot, string portable)
{
    string user = environment.get("GITHUB_USER");
    if (user.length == 0 || codeRoot.length == 0)
        return "";
    string candidate = buildPath(codeRoot, "github.com", user, "agent-rules", "user.md");
    if (!exists(candidate) || candidate == portable)
        return "";
    return candidate;
}

private bool fileContains(string path, string needle)
{
    if (path.length == 0 || !exists(path))
        return false;
    try
        return readText(path).indexOf(needle) >= 0;
    catch (Exception)
        return false;
}

unittest
{
    import std.file : rmdirRecurse, tempDir;

    auto root = buildPath(tempDir(), "vibrato-rule-layers");
    if (exists(root))
        rmdirRecurse(root);
    scope (exit)
        if (exists(root))
            rmdirRecurse(root);
    auto rules = buildPath(root, "github.com", "dev-centr", "agent-rules");
    mkdirRecurse(buildPath(rules, "general"));
    mkdirRecurse(buildPath(rules, "skills"));
    write(buildPath(rules, "user.md"), "portable\n");
    write(buildPath(rules, "general", "creator.md"), "house gate\n");
    write(buildPath(rules, "skills", "CATALOG.md"), "skills\n");
    write(buildPath(rules, "AGENTS.md"), "This org adopts the house format default.\n");
    auto repo = buildPath(root, "github.com", "dev-centr", "ibex");
    mkdirRecurse(repo);
    write(buildPath(repo, "AGENTS.md"), "project\n");
    write(buildPath(root, "machine.md"), "machine\n");

    auto none = resolveRuleLayers(root, "");
    assert(none.length == 9);
    assert(none[0].id == "portable" && none[0].present);
    assert(none[1].id == "org" && !none[1].present);
    assert(none[2].id == "project" && !none[2].present && !none[2].canCreate);
    assert(none[3].id == "house" && none[3].present);
    assert(none[3].detail.indexOf("Select a repository") >= 0);

    auto layers = resolveRuleLayers(root, repo);
    assert(layers[1].present);
    assert(layers[1].path.indexOf("agent-rules") >= 0);
    assert(layers[2].present);
    assert(layers[2].path.indexOf("ibex") >= 0);
    assert(layers[3].detail.indexOf("adopts") >= 0);
    assert(layers[5].id == "machine" && layers[5].present);

    auto other = buildPath(root, "github.com", "other-org", "tool");
    mkdirRecurse(other);
    auto foreign = resolveRuleLayers(root, other);
    assert(!foreign[1].present);
    assert(foreign[3].detail.indexOf("does not adopt") >= 0);
    assert(foreign[2].canCreate);
    assert(createLayerFile(foreign[2]).indexOf("Created") == 0);
    assert(exists(buildPath(other, "AGENTS.md")));
}

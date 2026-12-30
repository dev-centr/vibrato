/// Protobuf / `protorpc` client, CLI JSON fallback, offline demo trace,
/// and pure graph-illumination state model for Vibrato's Trace Search visualizer.
module modules.trace_search.client;

import core.thread : Thread;
import core.time : msecs;
import protorpc.codec;
import protorpc.envelope;
import protorpc.router;
import protorpc.transport;
import std.algorithm : canFind, max, min;
import std.array : appender;
import std.conv : to;
import std.file : exists;
import std.json;
import std.path : buildPath;
import std.process : Config, environment, execute;
import std.string : indexOf, startsWith, toLower;

enum string tsDefaultPipeUri = "pipe://devcentr-trace-search-v1";
enum string tsMethodPing = "/devcentr.trace_search.v1.TraceSearch/Ping";
enum string tsMethodRunSearch = "/devcentr.trace_search.v1.TraceSearch/RunSearch";
enum string tsMethodExpandNode = "/devcentr.trace_search.v1.TraceSearch/ExpandNode";
enum string tsMethodSubscribeTraces = "/devcentr.trace_search.v1.TraceSearch/SubscribeTraces";

// ---------------------------------------------------------------------------
// Wire contract DTOs matching `trace-search/proto/trace_search.proto`
// ---------------------------------------------------------------------------

enum TsNodeKind : uint
{
    unspecified = 0,
    file = 1,
    symbol = 2,
    docSection = 3,
    concept = 4,
}

enum TsEdgeKind : uint
{
    unspecified = 0,
    imports = 1,
    calls = 2,
    defines = 3,
    dependsOn = 4,
    supersedes = 5,
    contradicts = 6,
    partOf = 7,
    relatedTo = 8,
}

enum TsMatchStage : uint
{
    unspecified = 0,
    vector = 1,
    kv = 2,
    graph = 3,
    expanded = 4,
}

enum TsTraversalMode : uint
{
    beam = 0,
    ppr = 1,
}

struct TsEmpty
{
    mixin AssertValidProtoSchema!TsEmpty;
}

struct TsPingResponse
{
    @protoField(1) string version_;
    @protoField(2) string rootDir;
    @protoField(3) uint nodeCount;
    @protoField(4) uint edgeCount;
    @protoField(5) uint chunkCount;
    @protoField(6) uint kvTermCount;
    @protoField(7) uint embedDim;
    @protoField(8) ulong latestSeq;

    mixin AssertValidProtoSchema!TsPingResponse;
}

struct TsNodeMsg
{
    @protoField(1) string id;
    @protoField(2) TsNodeKind kind;
    @protoField(3) string label;
    @protoField(4) string filePath;
    @protoField(5) uint line;
    @protoField(6) string summary;
    @protoField(7) uint tokenEstimate;
    @protoField(8) TsMatchStage stage;
    @protoField(9) float score;
    @protoField(10) uint depth;
    @protoField(11) bool included;

    mixin AssertValidProtoSchema!TsNodeMsg;
}

struct TsEdgeMsg
{
    @protoField(1) string fromId;
    @protoField(2) string toId;
    @protoField(3) TsEdgeKind kind;
    @protoField(4) float weight;
    @protoField(5) float score;
    @protoField(6) uint depth;

    mixin AssertValidProtoSchema!TsEdgeMsg;
}

struct TsPrunedEdgeMsg
{
    @protoField(1) string fromId;
    @protoField(2) string toId;
    @protoField(3) TsEdgeKind kind;
    @protoField(4) float weight;
    @protoField(5) float score;
    @protoField(6) string reason;
    @protoField(7) string targetLabel;
    @protoField(8) string targetFilePath;

    mixin AssertValidProtoSchema!TsPrunedEdgeMsg;
}

struct TsMatchHitMsg
{
    @protoField(1) string chunkId;
    @protoField(2) string nodeId;
    @protoField(3) string filePath;
    @protoField(4) string symbolName;
    @protoField(5) uint startLine;
    @protoField(6) uint endLine;
    @protoField(7) string snippet;
    @protoField(8) TsMatchStage stage;
    @protoField(9) float score;
    @protoField(10) uint depth;
    @protoField(11) uint tokenEstimate;

    mixin AssertValidProtoSchema!TsMatchHitMsg;
}

struct TsKvHitMsg
{
    @protoField(1) string term;
    @protoField(2) string filePath;
    @protoField(3) uint line;
    @protoField(4) string chunkId;
    @protoField(5) string nodeId;

    mixin AssertValidProtoSchema!TsKvHitMsg;
}

struct TsSkeletonNodeMsg
{
    @protoField(1) string id;
    @protoField(2) TsNodeKind kind;
    @protoField(3) string label;
    @protoField(4) string filePath;
    @protoField(5) uint line;
    @protoField(6) bool included;
    @protoField(7) bool pruned;

    mixin AssertValidProtoSchema!TsSkeletonNodeMsg;
}

struct TsSearchRequest
{
    @protoField(1) string query;
    @protoField(2) TsTraversalMode mode;
    @protoField(3) uint tokenBudget;
    @protoField(4) float similarityThreshold;
    @protoField(5) uint maxDepth;
    @protoField(6) uint maxFanout;
    @protoField(7) uint seedTopK;

    mixin AssertValidProtoSchema!TsSearchRequest;
}

struct TsSearchResponse
{
    @protoField(1) ulong queryId;
    @protoField(2) string query;
    @protoField(3) TsTraversalMode mode;
    @protoField(4) uint tokenBudget;
    @protoField(5) uint tokensUsed;
    @protoField(6) string contextMarkdown;
    @protoField(7) TsNodeMsg[] seedNodes;
    @protoField(8) TsKvHitMsg[] kvHits;
    @protoField(9) TsNodeMsg[] includedNodes;
    @protoField(10) TsEdgeMsg[] traversedEdges;
    @protoField(11) TsPrunedEdgeMsg[] prunedEdges;
    @protoField(12) TsMatchHitMsg[] matches;
    @protoField(13) TsSkeletonNodeMsg[] skeleton;

    mixin AssertValidProtoSchema!TsSearchResponse;
}

struct TsExpandRequest
{
    @protoField(1) string nodeId;
    @protoField(2) uint tokenBudget;

    mixin AssertValidProtoSchema!TsExpandRequest;
}

struct TsExpandResponse
{
    @protoField(1) string nodeId;
    @protoField(2) uint tokenBudget;
    @protoField(3) uint tokensUsed;
    @protoField(4) TsNodeMsg node;
    @protoField(5) TsMatchHitMsg[] matches;
    @protoField(6) TsNodeMsg[] neighborNodes;
    @protoField(7) TsEdgeMsg[] edges;
    @protoField(8) TsPrunedEdgeMsg[] prunedEdges;

    mixin AssertValidProtoSchema!TsExpandResponse;
}

struct TsTraceEvent
{
    @protoField(1) ulong seq;
    @protoField(2) ulong queryId;
    @protoField(3) string eventKind;
    @protoField(4) TsMatchStage stage;
    @protoField(5) string query;
    @protoField(6) string nodeId;
    @protoField(7) string fromId;
    @protoField(8) string toId;
    @protoField(9) TsEdgeKind edgeKind;
    @protoField(10) float weight;
    @protoField(11) float score;
    @protoField(12) string reason;
    @protoField(13) uint tokenBudget;
    @protoField(14) uint tokensUsed;

    mixin AssertValidProtoSchema!TsTraceEvent;
}

struct TsSubscribeRequest
{
    @protoField(1) ulong afterSeq;
    @protoField(2) uint maxEvents;
    @protoField(3) uint waitMs;
    @protoField(4) string queryFilter;

    mixin AssertValidProtoSchema!TsSubscribeRequest;
}

struct TsTraceEventBatch
{
    @protoField(1) TsTraceEvent[] events;
    @protoField(2) ulong latestSeq;
    @protoField(3) bool streamComplete;

    mixin AssertValidProtoSchema!TsTraceEventBatch;
}

// ---------------------------------------------------------------------------
// Label helpers
// ---------------------------------------------------------------------------

string tsStageBadge(TsMatchStage s) @safe @nogc pure nothrow
{
    final switch (s)
    {
    case TsMatchStage.vector: return "VEC";
    case TsMatchStage.kv: return "KV";
    case TsMatchStage.graph: return "CHAIN";
    case TsMatchStage.expanded: return "EXP";
    case TsMatchStage.unspecified: return "NODE";
    }
}

string tsEdgeLabel(TsEdgeKind k) @safe @nogc pure nothrow
{
    final switch (k)
    {
    case TsEdgeKind.imports: return "imports";
    case TsEdgeKind.calls: return "calls";
    case TsEdgeKind.defines: return "defines";
    case TsEdgeKind.dependsOn: return "depends_on";
    case TsEdgeKind.supersedes: return "supersedes";
    case TsEdgeKind.contradicts: return "contradicts";
    case TsEdgeKind.partOf: return "part_of";
    case TsEdgeKind.relatedTo: return "related_to";
    case TsEdgeKind.unspecified: return "rel";
    }
}

TsMatchStage parseStage(string raw) @safe pure
{
    switch (raw.toLower())
    {
    case "vector": return TsMatchStage.vector;
    case "kv": return TsMatchStage.kv;
    case "graph": return TsMatchStage.graph;
    case "expanded": return TsMatchStage.expanded;
    default: return TsMatchStage.unspecified;
    }
}

TsEdgeKind parseEdgeKind(string raw) @safe pure
{
    switch (raw.toLower())
    {
    case "imports": return TsEdgeKind.imports;
    case "calls": return TsEdgeKind.calls;
    case "defines": return TsEdgeKind.defines;
    case "depends_on": return TsEdgeKind.dependsOn;
    case "supersedes": return TsEdgeKind.supersedes;
    case "contradicts": return TsEdgeKind.contradicts;
    case "part_of": return TsEdgeKind.partOf;
    case "related_to": return TsEdgeKind.relatedTo;
    default: return TsEdgeKind.unspecified;
    }
}

TsNodeKind parseNodeKind(string raw) @safe pure
{
    switch (raw.toLower())
    {
    case "file": return TsNodeKind.file;
    case "symbol": return TsNodeKind.symbol;
    case "doc_section": return TsNodeKind.docSection;
    case "concept": return TsNodeKind.concept;
    default: return TsNodeKind.unspecified;
    }
}

// ---------------------------------------------------------------------------
// Visualizer State & Hover-to-Illuminate Closure
// ---------------------------------------------------------------------------

struct TraceGraphState
{
    string query;
    TsTraversalMode mode = TsTraversalMode.beam;
    uint tokenBudget = 8000;
    uint tokensUsed;
    string sourceMode = "demo"; // "daemon" | "cli" | "demo"
    string statusMessage;
    ulong latestSeq;

    TsNodeMsg[] nodes;
    TsEdgeMsg[] edges;
    TsPrunedEdgeMsg[] prunedEdges;
    TsMatchHitMsg[] matches;
    TsKvHitMsg[] kvHits;
    TsSkeletonNodeMsg[] skeleton;

    string hoveredNodeId;
    string selectedNodeId;
    bool[string] expandedNodeIds;

    string activeFocusNodeId() const @safe @nogc pure nothrow
    {
        return hoveredNodeId.length ? hoveredNodeId : selectedNodeId;
    }
}

/// Result of computing upstream + downstream graph closure around a hovered/selected node.
struct IlluminationSet
{
    string focusNodeId;
    bool[string] litNodes;
    bool[string] upstreamNodes;
    bool[string] downstreamNodes;
    bool[size_t] litEdgeIndices;
    bool[size_t] litPrunedIndices;

    bool hasFocus() const @safe @nogc pure nothrow
    {
        return focusNodeId.length > 0;
    }

    bool isNodeHighlighted(string nid) const @safe @nogc pure nothrow
    {
        if (!focusNodeId.length)
            return true;
        return (nid in litNodes) !is null;
    }
}

/// Compute exact focus node + upstream/downstream connected chain along active edges.
IlluminationSet computeConnectedClosure(const ref TraceGraphState state, string focusNodeId) @safe
{
    IlluminationSet res;
    if (!focusNodeId.length)
        return res;

    res.focusNodeId = focusNodeId;
    res.litNodes[focusNodeId] = true;

    // Downstream BFS (focus -> toId).
    string[] dq = [focusNodeId];
    size_t head = 0;
    while (head < dq.length)
    {
        const cur = dq[head++];
        foreach (ei, ref e; state.edges)
        {
            if (e.fromId == cur)
            {
                res.litEdgeIndices[ei] = true;
                if (e.toId !in res.downstreamNodes && e.toId != focusNodeId)
                {
                    res.downstreamNodes[e.toId] = true;
                    res.litNodes[e.toId] = true;
                    dq ~= e.toId;
                }
            }
        }
    }

    // Upstream BFS (fromId -> focus).
    string[] uq = [focusNodeId];
    head = 0;
    while (head < uq.length)
    {
        const cur = uq[head++];
        foreach (ei, ref e; state.edges)
        {
            if (e.toId == cur)
            {
                res.litEdgeIndices[ei] = true;
                if (e.fromId !in res.upstreamNodes && e.fromId != focusNodeId)
                {
                    res.upstreamNodes[e.fromId] = true;
                    res.litNodes[e.fromId] = true;
                    uq ~= e.fromId;
                }
            }
        }
    }

    // Also illuminate pruned branches touching any lit node in the focused chain.
    foreach (pi, ref p; state.prunedEdges)
    {
        if ((p.fromId in res.litNodes) || p.toId == focusNodeId)
            res.litPrunedIndices[pi] = true;
    }
    return res;
}

/// Promote a pruned node into `state.nodes` after an `ExpandNode` call.
void applyExpansion(ref TraceGraphState state, const ref TsExpandResponse exp) @safe
{
    if (!exp.nodeId.length)
        return;
    state.expandedNodeIds[exp.nodeId] = true;

    bool foundTarget = false;
    foreach (ref n; state.nodes)
    {
        if (n.id == exp.nodeId)
        {
            n.stage = TsMatchStage.expanded;
            n.included = true;
            n.score = max(n.score, 0.75f);
            foundTarget = true;
            break;
        }
    }
    if (!foundTarget)
    {
        TsNodeMsg added = exp.node;
        if (!added.id.length) added.id = exp.nodeId;
        added.stage = TsMatchStage.expanded;
        added.included = true;
        state.nodes ~= added;
    }

    // Update skeleton status.
    foreach (ref sk; state.skeleton)
    {
        if (sk.id == exp.nodeId)
        {
            sk.included = true;
            sk.pruned = false;
        }
    }

    // Promote pruned edge pointing to exp.nodeId into active traversed edges.
    TsPrunedEdgeMsg[] remaining;
    foreach (ref p; state.prunedEdges)
    {
        if (p.toId == exp.nodeId)
        {
            state.edges ~= TsEdgeMsg(p.fromId, p.toId, p.kind, p.weight, max(0.5f, p.score), 1);
        }
        else
        {
            remaining ~= p;
        }
    }
    state.prunedEdges = remaining;

    // Add newly discovered neighbor nodes (skipping duplicates).
    bool[string] nodeSet;
    foreach (ref n; state.nodes)
        nodeSet[n.id] = true;
    foreach (ref nb; exp.neighborNodes)
    {
        if (nb.id !in nodeSet)
        {
            nodeSet[nb.id] = true;
            TsNodeMsg copy = nb;
            copy.stage = TsMatchStage.expanded;
            copy.included = true;
            state.nodes ~= copy;
        }
    }

    // Add newly discovered edges.
    bool[string] edgeSet;
    foreach (ref e; state.edges)
        edgeSet[e.fromId ~ "\0" ~ e.toId] = true;
    foreach (ref e; exp.edges)
    {
        const key = e.fromId ~ "\0" ~ e.toId;
        if (key !in edgeSet && (e.fromId in nodeSet) && (e.toId in nodeSet))
        {
            edgeSet[key] = true;
            state.edges ~= e;
        }
    }

    // Append new match snippets (deduplicated by chunkId).
    bool[string] matchSet;
    foreach (ref m; state.matches)
        matchSet[m.chunkId] = true;
    foreach (ref m; exp.matches)
    {
        if (m.chunkId !in matchSet)
        {
            matchSet[m.chunkId] = true;
            state.matches ~= m;
        }
    }

    // Surface newly discovered pruned grandchildren.
    bool[string] prunedSet;
    foreach (ref p; state.prunedEdges)
        prunedSet[p.fromId ~ "\0" ~ p.toId] = true;
    foreach (ref p; exp.prunedEdges)
    {
        const key = p.fromId ~ "\0" ~ p.toId;
        if ((p.toId !in nodeSet) && (key !in prunedSet))
        {
            prunedSet[key] = true;
            state.prunedEdges ~= p;
        }
    }

    state.tokensUsed += exp.tokensUsed;
    state.selectedNodeId = exp.nodeId;
}

/// Convert a `TsSearchResponse` protobuf message into visualizer `TraceGraphState`.
TraceGraphState stateFromResponse(const ref TsSearchResponse resp, string sourceMode = "daemon") @safe
{
    TraceGraphState st;
    st.query = resp.query;
    st.mode = resp.mode;
    st.tokenBudget = resp.tokenBudget;
    st.tokensUsed = resp.tokensUsed;
    st.sourceMode = sourceMode;
    st.nodes = resp.includedNodes.dup;
    st.edges = resp.traversedEdges.dup;
    st.prunedEdges = resp.prunedEdges.dup;
    st.matches = resp.matches.dup;
    st.kvHits = resp.kvHits.dup;
    st.skeleton = resp.skeleton.dup;
    if (st.matches.length)
        st.selectedNodeId = st.matches[0].nodeId;
    else if (st.nodes.length)
        st.selectedNodeId = st.nodes[0].id;
    st.statusMessage = to!string(st.nodes.length) ~ " lit · "
        ~ to!string(st.edges.length) ~ " edges · "
        ~ to!string(st.prunedEdges.length) ~ " pruned · "
        ~ to!string(st.tokensUsed) ~ "/" ~ to!string(st.tokenBudget) ~ " tokens (" ~ sourceMode ~ ")";
    return st;
}

// ---------------------------------------------------------------------------
// JSON CLI Fallback Parser (`trace-search query --json`)
// ---------------------------------------------------------------------------

TraceGraphState parseTraceJson(string rawJson, string sourceMode = "cli") @trusted
{
    TraceGraphState st;
    st.sourceMode = sourceMode;
    auto j = parseJSON(rawJson);
    if (j.type != JSONType.object)
        return st;

    if ("query" in j && j["query"].type == JSONType.string) st.query = j["query"].str;
    if ("mode" in j && j["mode"].type == JSONType.string)
        st.mode = j["mode"].str == "ppr" ? TsTraversalMode.ppr : TsTraversalMode.beam;
    if ("token_budget" in j) st.tokenBudget = cast(uint) j["token_budget"].integer;
    if ("tokens_used" in j) st.tokensUsed = cast(uint) j["tokens_used"].integer;

    if ("included_nodes" in j && j["included_nodes"].type == JSONType.array)
    {
        foreach (ref el; j["included_nodes"].array)
        {
            TsNodeMsg n;
            if ("id" in el) n.id = el["id"].str;
            if ("kind" in el) n.kind = parseNodeKind(el["kind"].str);
            if ("label" in el) n.label = el["label"].str;
            if ("file_path" in el) n.filePath = el["file_path"].str;
            if ("line" in el) n.line = cast(uint) el["line"].integer;
            if ("summary" in el) n.summary = el["summary"].str;
            if ("token_estimate" in el) n.tokenEstimate = cast(uint) el["token_estimate"].integer;
            if ("stage" in el) n.stage = parseStage(el["stage"].str);
            if ("score" in el) n.score = cast(float) getJsonDouble(el["score"]);
            if ("depth" in el) n.depth = cast(uint) el["depth"].integer;
            if ("included" in el) n.included = el["included"].type == JSONType.true_;
            st.nodes ~= n;
        }
    }

    if ("traversed_edges" in j && j["traversed_edges"].type == JSONType.array)
    {
        foreach (ref el; j["traversed_edges"].array)
        {
            TsEdgeMsg e;
            if ("from_id" in el) e.fromId = el["from_id"].str;
            if ("to_id" in el) e.toId = el["to_id"].str;
            if ("kind" in el) e.kind = parseEdgeKind(el["kind"].str);
            if ("weight" in el) e.weight = cast(float) getJsonDouble(el["weight"]);
            if ("score" in el) e.score = cast(float) getJsonDouble(el["score"]);
            if ("depth" in el) e.depth = cast(uint) el["depth"].integer;
            st.edges ~= e;
        }
    }

    if ("pruned_edges" in j && j["pruned_edges"].type == JSONType.array)
    {
        foreach (ref el; j["pruned_edges"].array)
        {
            TsPrunedEdgeMsg p;
            if ("from_id" in el) p.fromId = el["from_id"].str;
            if ("to_id" in el) p.toId = el["to_id"].str;
            if ("kind" in el) p.kind = parseEdgeKind(el["kind"].str);
            if ("weight" in el) p.weight = cast(float) getJsonDouble(el["weight"]);
            if ("score" in el) p.score = cast(float) getJsonDouble(el["score"]);
            if ("reason" in el) p.reason = el["reason"].str;
            if ("target_label" in el) p.targetLabel = el["target_label"].str;
            if ("target_file_path" in el) p.targetFilePath = el["target_file_path"].str;
            st.prunedEdges ~= p;
        }
    }

    if ("matches" in j && j["matches"].type == JSONType.array)
    {
        foreach (ref el; j["matches"].array)
        {
            TsMatchHitMsg m;
            if ("chunk_id" in el) m.chunkId = el["chunk_id"].str;
            if ("node_id" in el) m.nodeId = el["node_id"].str;
            if ("file_path" in el) m.filePath = el["file_path"].str;
            if ("symbol_name" in el) m.symbolName = el["symbol_name"].str;
            if ("start_line" in el) m.startLine = cast(uint) el["start_line"].integer;
            if ("end_line" in el) m.endLine = cast(uint) el["end_line"].integer;
            if ("snippet" in el) m.snippet = el["snippet"].str;
            if ("stage" in el) m.stage = parseStage(el["stage"].str);
            if ("score" in el) m.score = cast(float) getJsonDouble(el["score"]);
            if ("depth" in el) m.depth = cast(uint) el["depth"].integer;
            if ("token_estimate" in el) m.tokenEstimate = cast(uint) el["token_estimate"].integer;
            st.matches ~= m;
        }
    }

    if ("skeleton" in j && j["skeleton"].type == JSONType.array)
    {
        foreach (ref el; j["skeleton"].array)
        {
            TsSkeletonNodeMsg s;
            if ("id" in el) s.id = el["id"].str;
            if ("kind" in el) s.kind = parseNodeKind(el["kind"].str);
            if ("label" in el) s.label = el["label"].str;
            if ("file_path" in el) s.filePath = el["file_path"].str;
            if ("line" in el) s.line = cast(uint) el["line"].integer;
            if ("included" in el) s.included = el["included"].type == JSONType.true_;
            if ("pruned" in el) s.pruned = el["pruned"].type == JSONType.true_;
            st.skeleton ~= s;
        }
    }

    if (st.matches.length)
        st.selectedNodeId = st.matches[0].nodeId;
    st.statusMessage = to!string(st.nodes.length) ~ " lit · "
        ~ to!string(st.edges.length) ~ " edges · "
        ~ to!string(st.prunedEdges.length) ~ " pruned (" ~ sourceMode ~ ")";
    return st;
}

private double getJsonDouble(JSONValue v) @trusted
{
    if (v.type == JSONType.float_) return v.floating;
    if (v.type == JSONType.integer) return cast(double) v.integer;
    if (v.type == JSONType.uinteger) return cast(double) v.uinteger;
    return 0.0;
}

// ---------------------------------------------------------------------------
// Live Daemon Client (`protorpc`) + CLI Discovery + Built-In Demo Trace
// ---------------------------------------------------------------------------

string findTraceSearchExe() @trusted
{
    import std.algorithm : splitter;
    version (Windows)
    {
        auto la = environment.get("LOCALAPPDATA", "");
        auto up = environment.get("USERPROFILE", "");
        foreach (cand; [
            buildPath(up, ".local", "bin", "trace-search.exe"),
            buildPath(la, "Programs", "trace-search", "trace-search.exe"),
            `Z:\code\github.com\dev-centr\trace-search\trace-search.exe`,
        ])
        {
            if (cand.length && exists(cand))
                return cand;
        }
        foreach (dir; splitter(environment.get("PATH", ""), ';'))
        {
            if (!dir.length) continue;
            auto p = buildPath(dir, "trace-search.exe");
            if (exists(p)) return p;
        }
    }
    else
    {
        foreach (dir; splitter(environment.get("PATH", ""), ':'))
        {
            if (!dir.length) continue;
            auto p = buildPath(dir, "trace-search");
            if (exists(p)) return p;
        }
    }
    return "";
}

/// Built-in offline demo trace illustrating `A -> B -> C -> D`, KV exact hit,
/// pruned branches with weight scores, and dimmed workspace skeleton.
TraceGraphState buildDemoTraceState(string query = "gateway timeout login failure",
    TsTraversalMode mode = TsTraversalMode.beam, uint budget = 4000) @safe
{
    TraceGraphState st;
    st.query = query.length ? query : "gateway timeout login failure";
    st.mode = mode;
    st.tokenBudget = budget;
    st.tokensUsed = 540;
    st.sourceMode = "demo";
    st.statusMessage = "Demo trace (daemon offline) — hover/select a match to illuminate its chain, or click a dashed node to expand.";

    st.nodes = [
        TsNodeMsg("file:entry_a.d", TsNodeKind.file, "entry_a.d", "entry_a.d", 1, "Handles gateway timeout login failures", 92, TsMatchStage.vector, 0.89f, 0, true),
        TsNodeMsg("file:exact_ref.d", TsNodeKind.file, "exact_ref.d", "exact_ref.d", 1, "ZXQ_MAGIC_SALT exact KV reference", 64, TsMatchStage.kv, 0.78f, 0, true),
        TsNodeMsg("file:router_b.d", TsNodeKind.file, "router_b.d", "router_b.d", 1, "Routes session lease validation", 78, TsMatchStage.graph, 0.69f, 1, true),
        TsNodeMsg("file:validator_c.d", TsNodeKind.file, "validator_c.d", "validator_c.d", 1, "Checks lease expiration window", 86, TsMatchStage.graph, 0.56f, 2, true),
        TsNodeMsg("file:root_d.d", TsNodeKind.file, "root_d.d", "root_d.d", 1, "Root cause: negative clock drift multiplier", 96, TsMatchStage.graph, 0.44f, 3, true),
    ];

    st.edges = [
        TsEdgeMsg("file:entry_a.d", "file:router_b.d", TsEdgeKind.calls, 0.90f, 0.69f, 1),
        TsEdgeMsg("file:router_b.d", "file:validator_c.d", TsEdgeKind.imports, 0.88f, 0.56f, 2),
        TsEdgeMsg("file:validator_c.d", "file:root_d.d", TsEdgeKind.calls, 0.90f, 0.44f, 3),
        TsEdgeMsg("file:exact_ref.d", "file:validator_c.d", TsEdgeKind.dependsOn, 0.84f, 0.51f, 1),
    ];

    st.prunedEdges = [
        TsPrunedEdgeMsg("file:router_b.d", "file:metrics_sink.d", TsEdgeKind.relatedTo, 0.55f, 0.17f, "threshold", "metrics_sink.d", "metrics_sink.d"),
        TsPrunedEdgeMsg("file:validator_c.d", "file:legacy_auth.md", TsEdgeKind.supersedes, 0.68f, 0.21f, "budget", "legacy_auth.md", "legacy_auth.md"),
        TsPrunedEdgeMsg("file:root_d.d", "file:ntp_sync.d", TsEdgeKind.dependsOn, 0.72f, 0.24f, "max_depth", "ntp_sync.d", "ntp_sync.d"),
    ];

    st.matches = [
        TsMatchHitMsg("c0", "file:entry_a.d", "entry_a.d", "handleLoginGatewayError", 3, 18,
            "// Handles gateway timeout login failures\nvoid handleLoginGatewayError() { routeSessionCheck(); }",
            TsMatchStage.vector, 0.89f, 0, 92),
        TsMatchHitMsg("c1", "file:exact_ref.d", "exact_ref.d", "ZXQ_MAGIC_SALT", 1, 8,
            "enum ZXQ_MAGIC_SALT = 91;\nint computeZXQ() { return ZXQ_MAGIC_SALT; }",
            TsMatchStage.kv, 0.78f, 0, 64),
        TsMatchHitMsg("c2", "file:router_b.d", "router_b.d", "routeSessionCheck", 3, 14,
            "void routeSessionCheck() { validateLeaseWindow(); }",
            TsMatchStage.graph, 0.69f, 1, 78),
        TsMatchHitMsg("c3", "file:validator_c.d", "validator_c.d", "validateLeaseWindow", 3, 16,
            "void validateLeaseWindow() { readSkewOffset(); }",
            TsMatchStage.graph, 0.56f, 2, 86),
        TsMatchHitMsg("c4", "file:root_d.d", "root_d.d", "readSkewOffset", 2, 12,
            "// Root cause: hardcoded negative clock drift multiplier.\nint readSkewOffset() { return -420; }",
            TsMatchStage.graph, 0.44f, 3, 96),
    ];

    st.skeleton = [
        TsSkeletonNodeMsg("file:entry_a.d", TsNodeKind.file, "entry_a.d", "entry_a.d", 1, true, false),
        TsSkeletonNodeMsg("file:exact_ref.d", TsNodeKind.file, "exact_ref.d", "exact_ref.d", 1, true, false),
        TsSkeletonNodeMsg("file:router_b.d", TsNodeKind.file, "router_b.d", "router_b.d", 1, true, false),
        TsSkeletonNodeMsg("file:validator_c.d", TsNodeKind.file, "validator_c.d", "validator_c.d", 1, true, false),
        TsSkeletonNodeMsg("file:root_d.d", TsNodeKind.file, "root_d.d", "root_d.d", 1, true, false),
        TsSkeletonNodeMsg("file:metrics_sink.d", TsNodeKind.file, "metrics_sink.d", "metrics_sink.d", 1, false, true),
        TsSkeletonNodeMsg("file:legacy_auth.md", TsNodeKind.file, "legacy_auth.md", "legacy_auth.md", 1, false, true),
        TsSkeletonNodeMsg("file:ntp_sync.d", TsNodeKind.file, "ntp_sync.d", "ntp_sync.d", 1, false, true),
        TsSkeletonNodeMsg("file:theme_tokens.d", TsNodeKind.file, "theme_tokens.d", "theme_tokens.d", 1, false, false),
        TsSkeletonNodeMsg("file:icon_atlas.d", TsNodeKind.file, "icon_atlas.d", "icon_atlas.d", 1, false, false),
        TsSkeletonNodeMsg("file:cli_help.kdl", TsNodeKind.file, "cli_help.kdl", "cli_help.kdl", 1, false, false),
    ];
    st.selectedNodeId = "file:root_d.d";
    return st;
}

/// Offline demo expansion response when the user clicks a pruned branch without a live daemon.
TsExpandResponse buildDemoExpandResponse(string nodeId) @safe
{
    TsExpandResponse resp;
    resp.nodeId = nodeId;
    resp.tokenBudget = 2000;
    resp.tokensUsed = 68;
    resp.node = TsNodeMsg(nodeId, TsNodeKind.file, nodeId.startsWith("file:") ? nodeId[5 .. $] : nodeId,
        nodeId.startsWith("file:") ? nodeId[5 .. $] : nodeId, 1,
        "Expanded on demand (offline preview)", 68, TsMatchStage.expanded, 0.75f, 1, true);
    resp.matches = [
        TsMatchHitMsg("exp:" ~ nodeId, nodeId, resp.node.filePath, "expanded", 1, 14,
            "// Expanded branch " ~ resp.node.label ~ " (start `trace-search serve` for live workspace contents).",
            TsMatchStage.expanded, 0.75f, 1, 68),
    ];
    return resp;
}

/// Run a query via `protorpc` daemon first, then CLI JSON fallback, then built-in demo state.
TraceGraphState runTraceQuery(string query, TsTraversalMode mode, uint tokenBudget,
    string endpointUri = tsDefaultPipeUri, string indexDir = ".trace-search") @trusted
{
    // 1. Live `protorpc` daemon (Protobuf wire protocol).
    try
    {
        auto tr = connect(endpointUri);
        scope (exit) tr.close();
        TsSearchRequest req;
        req.query = query;
        req.mode = mode;
        req.tokenBudget = tokenBudget > 0 ? tokenBudget : 4000;
        req.similarityThreshold = 0.06f;
        req.maxDepth = 6;
        req.maxFanout = 8;
        req.seedTopK = 6;
        TsSearchResponse resp;
        auto res = callProto!(TsSearchRequest, TsSearchResponse)(tr, tsMethodRunSearch, req, resp);
        if (res.isOk)
            return stateFromResponse(resp, "daemon");
    }
    catch (Exception)
    {
    }

    // 2. CLI `--json` fallback if `trace-search` executable and index exist.
    auto exe = findTraceSearchExe();
    if (exe.length && exists(indexDir))
    {
        try
        {
            const modeStr = mode == TsTraversalMode.ppr ? "ppr" : "beam";
            auto proc = execute([exe, "query", query, "--index", indexDir, "--mode", modeStr,
                "--budget", to!string(tokenBudget), "--json"],
                cast(const(string[string])) null, Config.suppressConsole);
            if (proc.status == 0 && proc.output.length)
                return parseTraceJson(proc.output, "cli");
        }
        catch (Exception)
        {
        }
    }

    // 3. Offline demo fallback so UI renders full spatial experience immediately.
    return buildDemoTraceState(query, mode, tokenBudget);
}

/// Invoke `ExpandNode` via `protorpc` daemon, falling back to CLI or demo preview.
TsExpandResponse runExpandNode(string nodeId, uint tokenBudget = 2000,
    string endpointUri = tsDefaultPipeUri, string indexDir = ".trace-search") @trusted
{
    try
    {
        auto tr = connect(endpointUri);
        scope (exit) tr.close();
        TsExpandRequest req;
        req.nodeId = nodeId;
        req.tokenBudget = tokenBudget;
        TsExpandResponse resp;
        auto res = callProto!(TsExpandRequest, TsExpandResponse)(tr, tsMethodExpandNode, req, resp);
        if (res.isOk)
            return resp;
    }
    catch (Exception)
    {
    }

    return buildDemoExpandResponse(nodeId);
}

/// Poll live `SubscribeTraces` events from the daemon since `afterSeq`.
bool pollTraceEvents(ulong afterSeq, out TsTraceEventBatch batch, string endpointUri = tsDefaultPipeUri) @trusted
{
    try
    {
        auto tr = connect(endpointUri);
        scope (exit) tr.close();
        TsSubscribeRequest req;
        req.afterSeq = afterSeq;
        req.maxEvents = 64;
        req.waitMs = 0;
        auto res = callProto!(TsSubscribeRequest, TsTraceEventBatch)(tr, tsMethodSubscribeTraces, req, batch);
        return res.isOk;
    }
    catch (Exception)
    {
        return false;
    }
}

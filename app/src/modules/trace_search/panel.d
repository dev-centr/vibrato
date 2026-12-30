/// Embedded Spatial Search-Trace Visualizer panel inside Vibrato.
/// Couples the spatial `TraceCanvas` with the sentence preview pane (hover/select-to-illuminate)
/// and on-demand pruned-branch expansion over `protorpc`.
module modules.trace_search.panel;

import dui;
import modules.trace_search.canvas;
import modules.trace_search.client;
import std.algorithm : max;
import std.conv : to;
import std.format : format;
import ui.context;
import ui.kit;

private ClickHandler makeModeClick(TraceSearchPanel p, TsTraversalMode m) @trusted
{
    return () @trusted {
        p.mode = m;
        p.runSearchAsync();
    };
}

private ClickHandler makeBudgetClick(TraceSearchPanel p, uint b) @trusted
{
    return () @trusted {
        p.tokenBudget = b;
        p.runSearchAsync();
    };
}

private ClickHandler makeMatchClick(TraceSearchPanel p, string nid) @trusted
{
    return () @trusted {
        p.state.selectedNodeId = nid;
        p.state.hoveredNodeId = "";
        uiRebuild();
    };
}

private ClickHandler makeExpandClick(TraceSearchPanel p, string nid) @trusted
{
    return () @trusted { p.expandNodeAsync(nid); };
}

class TraceSearchPanel
{
    State!string query;
    TsTraversalMode mode = TsTraversalMode.beam;
    uint tokenBudget = 4000;
    string endpointUri = tsDefaultPipeUri;
    string indexDir = ".trace-search";
    bool loading;
    bool liveSubscribe;
    TraceGraphState state;
    CanvasLayoutCache canvasCache;

    this()
    {
        query = State!string("gateway timeout login failure");
        state = buildDemoTraceState(query.value, mode, tokenBudget);
    }

    void runSearchAsync() @trusted
    {
        if (loading)
            return;
        loading = true;
        const q = query.value.length ? query.value : "gateway timeout login failure";
        const m = mode;
        const b = tokenBudget;
        const ep = endpointUri;
        const idir = indexDir;
        TraceGraphState next;
        runAsync("trace-search-query", () {
            next = runTraceQuery(q, m, b, ep, idir);
        }, (string taskErr) {
            loading = false;
            if (taskErr.length)
                state.statusMessage = "Trace error: " ~ taskErr;
            else
                state = next;
            uiRebuild();
        });
    }

    void expandNodeAsync(string nodeId) @trusted
    {
        if (!nodeId.length || loading)
            return;
        loading = true;
        const ep = endpointUri;
        const idir = indexDir;
        TsExpandResponse resp;
        runAsync("trace-search-expand", () {
            resp = runExpandNode(nodeId, 2000, ep, idir);
        }, (string taskErr) {
            loading = false;
            if (taskErr.length)
                state.statusMessage = "Expand error: " ~ taskErr;
            else
            {
                applyExpansion(state, resp);
                state.statusMessage = "Expanded " ~ nodeId ~ " (" ~ to!string(resp.tokensUsed) ~ " tokens)";
            }
            uiRebuild();
        });
    }

    void pollLiveTraceAsync() @trusted
    {
        if (!liveSubscribe)
            return;
        const after = state.latestSeq;
        const ep = endpointUri;
        TsTraceEventBatch batch;
        bool ok;
        runAsync("trace-search-poll", () {
            ok = pollTraceEvents(after, batch, ep);
        }, (string _) {
            if (ok && batch.events.length)
            {
                state.latestSeq = batch.latestSeq;
                state.statusMessage = "Live stream: " ~ to!string(batch.events.length)
                    ~ " event(s) received (seq=" ~ to!string(batch.latestSeq) ~ ")";
                uiRebuild();
            }
        });
    }

    void loadDemo() @trusted
    {
        state = buildDemoTraceState(query.value, mode, tokenBudget);
        uiRebuild();
    }

    Widget build() @trusted
    {
        const cw = contentWidth();
        Widget[] chips;
        chips ~= Btn("Beam", makeModeClick(this, TsTraversalMode.beam),
            mode == TsTraversalMode.beam ? ButtonVariant.accent : ButtonVariant.secondary);
        chips ~= Btn("PPR", makeModeClick(this, TsTraversalMode.ppr),
            mode == TsTraversalMode.ppr ? ButtonVariant.accent : ButtonVariant.secondary);
        foreach (b; [2000u, 4000u, 8000u])
        {
            chips ~= Btn(to!string(b) ~ " tok", makeBudgetClick(this, b),
                tokenBudget == b ? ButtonVariant.accent : ButtonVariant.secondary);
        }
        chips ~= Btn(liveSubscribe ? "Live On" : "Poll Live", () @trusted {
            liveSubscribe = !liveSubscribe;
            if (liveSubscribe)
                pollLiveTraceAsync();
            uiRebuild();
        }, liveSubscribe ? ButtonVariant.accent : ButtonVariant.bordered);
        chips ~= Btn("Demo Trace", () @trusted { loadDemo(); }, ButtonVariant.plain);

        auto topBar = WideRow(
            VStack(Field(&query, "Trace query (e.g. gateway timeout login failure)…",
                () @trusted { runSearchAsync(); }))
                .flexGrow(1).alignItems(AlignItems.Stretch),
            PrimaryBtn(loading ? "Tracing…" : "Trace", () @trusted { runSearchAsync(); })
        );

        const float canvasH = max(320f, 400f);
        auto canvas = TraceCanvas(state, &canvasCache, canvasH,
            (string hid) @safe {
                if (hid != state.hoveredNodeId)
                {
                    state.hoveredNodeId = hid;
                    uiRebuild();
                }
            },
            (string nid, bool isPruned) @safe {
                if (isPruned)
                    expandNodeAsync(nid);
                else
                {
                    state.selectedNodeId = nid;
                    state.hoveredNodeId = "";
                    uiRebuild();
                }
            });

        // Sentence preview pane coupled to canvas illumination.
        const focusId = state.activeFocusNodeId();
        auto illum = computeConnectedClosure(state, focusId);
        const float previewWrap = max(180f, cw * 0.36f - 48f);
        Widget[] matchRows;
        foreach (ref m; state.matches)
        {
            const nid = m.nodeId;
            const bool isSelected = nid == state.selectedNodeId;
            const bool isConnected = !illum.hasFocus() || illum.isNodeHighlighted(nid);
            const hdr = "[" ~ tsStageBadge(m.stage) ~ " · d=" ~ to!string(m.depth)
                ~ " · " ~ format("%.2f", m.score) ~ "] " ~ m.filePath ~ ":" ~ to!string(m.startLine);
            auto row = ClickRow(
                VStack(
                    Label(isConnected ? hdr : ("· " ~ hdr), LabelStyle.caption),
                    Muted(m.snippet.length > 160 ? m.snippet[0 .. 160] ~ "…" : m.snippet, previewWrap)
                ).spacing(2).width(Length.percent(100)).alignItems(AlignItems.Stretch),
                isSelected,
                makeMatchClick(this, nid)
            ).onPointer((PointerEvent ev) @safe {
                if (ev.phase == PointerPhase.Move && state.hoveredNodeId != nid)
                {
                    state.hoveredNodeId = nid;
                    uiRebuild();
                }
            });
            matchRows ~= row;
        }
        if (!matchRows.length)
            matchRows ~= Muted("Run a trace query to inspect lit nodes and sentence matches.", previewWrap);

        Widget splitView;
        if (cw >= 820f)
        {
            splitView = HStack(
                VStack(canvas).flexGrow(1).width(0).alignItems(AlignItems.Stretch),
                Card(
                    Label("Sentence Previews", LabelStyle.headline),
                    Muted("Select or hover a match to illuminate its source node & upstream/downstream chain.", previewWrap),
                    LongCol(matchRows, 6)
                ).width(max(260f, cw * 0.37f)).clipContent(true)
            ).spacing(12).alignItems(AlignItems.Start).width(Length.percent(100));
        }
        else
        {
            splitView = Col(canvas, Card(Label("Sentence Previews", LabelStyle.headline), LongCol(matchRows, 6))).spacing(12);
        }

        // Pruned-branch inspector cards (click Expand to call `ExpandNode`).
        Widget[] prunedCards;
        foreach (ref pe; state.prunedEdges)
        {
            const tgt = pe.toId;
            const lbl = pe.targetLabel.length ? pe.targetLabel : tgt;
            prunedCards ~= Card(
                HStack(
                    VStack(
                        Label(lbl, LabelStyle.headline),
                        Label(tsEdgeLabel(pe.kind) ~ " · " ~ pe.reason ~ " · score=" ~ format("%.2f", pe.score), LabelStyle.caption)
                    ).spacing(2).flexGrow(1),
                    Btn("Expand", makeExpandClick(this, tgt), ButtonVariant.bordered)
                ).spacing(8).alignItems(AlignItems.Center).width(Length.percent(100))
            );
        }

        Widget prunedSection = prunedCards.length
            ? Card(
                Label("Pruned Branches (" ~ to!string(prunedCards.length) ~ ")", LabelStyle.headline),
                Muted("Click a dashed node on the canvas or Expand below to invoke ExpandNode on demand."),
                LongCol(prunedCards, 6)
            )
            : Muted("No pruned branches for the current trace.");

        return Col(
            PageHeader("Trace Search",
                "Spatial 3-stage retrieval visualizer (Vector -> KV -> Graph) coupled over protorpc."),
            topBar,
            ButtonWrap(chips, null, cw - 32f),
            Muted(state.statusMessage),
            splitView,
            prunedSection
        ).spacing(12);
    }
}

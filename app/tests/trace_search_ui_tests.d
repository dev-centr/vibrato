module trace_search_ui_tests;

import modules.trace_search.canvas;
import modules.trace_search.client;
import protorpc.codec : decodeMessage, encodeMessage;

unittest // Hover-to-illuminate graph closure highlights upstream + downstream chain and dims unrelated nodes
{
    auto st = buildDemoTraceState();
    // Add an unrelated lit node with no edges to A -> B -> C -> D.
    st.nodes ~= TsNodeMsg("file:island.d", TsNodeKind.file, "island.d", "island.d", 1,
        "Unrelated island", 30, TsMatchStage.vector, 0.4f, 0, true);

    // Focusing validator_c.d should illuminate:
    //   upstream: router_b.d, entry_a.d, exact_ref.d
    //   downstream: root_d.d
    //   NOT: island.d
    auto illum = computeConnectedClosure(st, "file:validator_c.d");
    assert(illum.hasFocus());
    assert(illum.isNodeHighlighted("file:validator_c.d"));
    assert(illum.isNodeHighlighted("file:entry_a.d"), "Upstream A must illuminate");
    assert(illum.isNodeHighlighted("file:router_b.d"), "Upstream B must illuminate");
    assert(illum.isNodeHighlighted("file:exact_ref.d"), "Upstream KV ref must illuminate");
    assert(illum.isNodeHighlighted("file:root_d.d"), "Downstream root D must illuminate");
    assert(!illum.isNodeHighlighted("file:island.d"), "Unrelated island must dim");
    assert(illum.litEdgeIndices.length == 4);
}

unittest // Pruned branch expansion promotes node, updates skeleton, and adds match snippet
{
    auto st = buildDemoTraceState();
    const initialPruned = st.prunedEdges.length;
    assert(initialPruned >= 2);

    const targetId = st.prunedEdges[0].toId;
    auto exp = buildDemoExpandResponse(targetId);
    applyExpansion(st, exp);

    assert(targetId in st.expandedNodeIds);
    assert(st.prunedEdges.length == initialPruned - 1);
    assert(st.selectedNodeId == targetId);

    bool foundPromoted = false;
    foreach (ref n; st.nodes)
        if (n.id == targetId && n.stage == TsMatchStage.expanded && n.included)
            foundPromoted = true;
    assert(foundPromoted, "Expanded node must be promoted to included with expanded stage");

    bool foundSkel = false;
    foreach (ref sk; st.skeleton)
        if (sk.id == targetId && sk.included && !sk.pruned)
            foundSkel = true;
    assert(foundSkel, "Skeleton entry must flip from pruned to included");
}

unittest // JSON CLI fallback parser builds valid TraceGraphState
{
    enum sample = `{
        "query": "clock drift",
        "mode": "ppr",
        "token_budget": 4000,
        "tokens_used": 180,
        "included_nodes": [
            {"id": "file:a.d", "kind": "file", "label": "a.d", "file_path": "a.d", "line": 1, "summary": "entry", "token_estimate": 50, "stage": "vector", "score": 0.9, "depth": 0, "included": true},
            {"id": "file:b.d", "kind": "file", "label": "b.d", "file_path": "b.d", "line": 1, "summary": "dep", "token_estimate": 60, "stage": "graph", "score": 0.6, "depth": 1, "included": true}
        ],
        "traversed_edges": [
            {"from_id": "file:a.d", "to_id": "file:b.d", "kind": "depends_on", "weight": 0.94, "score": 0.6, "depth": 1}
        ],
        "pruned_edges": [
            {"from_id": "file:b.d", "to_id": "file:c.d", "kind": "calls", "weight": 0.9, "score": 0.2, "reason": "budget", "target_label": "c.d", "target_file_path": "c.d"}
        ],
        "matches": [
            {"chunk_id": "c0", "node_id": "file:a.d", "file_path": "a.d", "symbol_name": "main", "start_line": 1, "end_line": 10, "snippet": "drift", "stage": "vector", "score": 0.9, "depth": 0, "token_estimate": 50}
        ],
        "skeleton": [
            {"id": "file:a.d", "kind": "file", "label": "a.d", "file_path": "a.d", "line": 1, "included": true, "pruned": false},
            {"id": "file:c.d", "kind": "file", "label": "c.d", "file_path": "c.d", "line": 1, "included": false, "pruned": true}
        ]
    }`;

    auto st = parseTraceJson(sample, "cli");
    assert(st.sourceMode == "cli");
    assert(st.mode == TsTraversalMode.ppr);
    assert(st.nodes.length == 2);
    assert(st.edges.length == 1);
    assert(st.prunedEdges.length == 1);
    assert(st.matches.length == 1);
    assert(st.skeleton.length == 2);
}

unittest // Spatial layout produces valid coordinates and hitTest matches lit/pruned nodes
{
    auto st = buildDemoTraceState();
    auto rects = computeSpatialLayout(st, 720f, 400f);
    assert(rects.length >= st.nodes.length + st.prunedEdges.length);

    CanvasLayoutCache cache;
    cache.originX = 10f;
    cache.originY = 20f;
    cache.width = 720f;
    cache.height = 400f;
    cache.items = rects;

    const firstLit = rects[0];
    CanvasNodeRect hit;
    assert(cache.hitTest(cache.originX + firstLit.cx, cache.originY + firstLit.cy, hit));
    assert(hit.nodeId == firstLit.nodeId);

    // Hit-test far outside returns false.
    assert(!cache.hitTest(0f, 0f, hit));
}

unittest // protorpc binary wire round-trip matches trace-search contract
{
    TsSearchRequest req;
    req.query = "gateway timeout";
    req.mode = TsTraversalMode.ppr;
    req.tokenBudget = 4096;
    req.maxDepth = 5;
    auto reqBytes = encodeMessage(req);
    TsSearchRequest decReq;
    assert(decodeMessage(reqBytes, decReq) == 0);
    assert(decReq.query == req.query);
    assert(decReq.mode == TsTraversalMode.ppr);
    assert(decReq.tokenBudget == 4096);

    TsTraceEvent ev;
    ev.seq = 42;
    ev.eventKind = "edge_traversed";
    ev.stage = TsMatchStage.graph;
    ev.fromId = "file:a.d";
    ev.toId = "file:b.d";
    ev.edgeKind = TsEdgeKind.dependsOn;
    ev.weight = 0.94f;
    auto evBytes = encodeMessage(ev);
    TsTraceEvent decEv;
    assert(decodeMessage(evBytes, decEv) == 0);
    assert(decEv.seq == 42 && decEv.edgeKind == TsEdgeKind.dependsOn);
}

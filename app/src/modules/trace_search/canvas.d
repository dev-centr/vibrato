/// Spatial search-trace canvas rendered directly via DUI `hintCustomPaint` (`DisplayList`).
/// Displays dimmed workspace skeleton, brightly lit Vector/KV/Chain/Expanded nodes,
/// directional edges with weights, dashed pruned branches, and hover-to-illuminate coupling.
module modules.trace_search.canvas;

import dew;
import dui;
import dui.theme_paint : hintCustomPaint;
import modules.trace_search.client;
import std.algorithm : max, min;
import std.format : format;
import std.math : cos, sin, sqrt;

struct CanvasNodeRect
{
    string nodeId;
    string label;
    float cx = 0;
    float cy = 0;
    float radius = 18;
    bool pruned = false;
    bool skeletonOnly = false;
    TsMatchStage stage = TsMatchStage.unspecified;
    float score = 0;
    uint depth = 0;
}

/// Cached layout coordinates for hit testing clicks/hovers identically to painted positions.
struct CanvasLayoutCache
{
    float originX = 0;
    float originY = 0;
    float width = 0;
    float height = 0;
    CanvasNodeRect[] items;

    bool hitTest(float px, float py, out CanvasNodeRect found) const @safe @nogc pure nothrow
    {
        const float lx = px - originX;
        const float ly = py - originY;
        // Prefer interactive lit & pruned nodes over skeleton background nodes.
        foreach_reverse (ref it; items)
        {
            if (it.skeletonOnly)
                continue;
            const dx = lx - it.cx;
            const dy = ly - it.cy;
            const r = it.radius + 6f;
            if (dx * dx + dy * dy <= r * r)
            {
                found = it;
                return true;
            }
        }
        return false;
    }
}

private string shortLabel(string s, size_t maxChars = 18) @safe pure
{
    if (s.length <= maxChars)
        return s;
    return s[0 .. maxChars - 1] ~ "…";
}

/// Deterministic layered spatial layout:
/// - Column 0: Vector seeds (Stage A) & KV exact refs (Stage B)
/// - Columns 1..D: Traversed dependency chain nodes by hop depth (`A -> B -> C -> D`)
/// - Lower band: Pruned branches (dashed/faded with weight scores)
/// - Background margin: Dimmed workspace structural skeleton
CanvasNodeRect[] computeSpatialLayout(const ref TraceGraphState state, float w, float h) @safe
{
    CanvasNodeRect[] out_;
    if (w < 120f || h < 120f)
        return out_;

    const float padX = 58f;
    const float padTop = 52f;
    const float mainH = max(120f, h * 0.60f);
    const float prunedY = min(h - 76f, padTop + mainH * 0.86f + 22f);
    const float skelY = h - 26f;

    uint maxDepth = 0;
    bool[string] placed;
    TsNodeMsg[][uint] byDepth;
    foreach (ref n; state.nodes)
    {
        uint col = n.depth;
        if (n.stage == TsMatchStage.vector || n.stage == TsMatchStage.kv)
            col = 0;
        else if (col == 0)
            col = 1;
        byDepth[col] ~= n;
        if (col > maxDepth)
            maxDepth = col;
    }

    const uint numCols = max(uint(1), maxDepth + 1);
    const float spanW = max(100f, w - padX * 2f);
    const float colStep = numCols > 1 ? spanW / cast(float)(numCols - 1) : 0f;

    foreach (uint col; 0 .. numCols)
    {
        auto pList = col in byDepth;
        if (pList is null || !(*pList).length)
            continue;
        auto list = *pList;
        const float cx = numCols > 1 ? (padX + colStep * col) : (w * 0.5f);
        const float stepY = mainH / cast(float)(list.length + 1);
        foreach (i, ref n; list)
        {
            const float cy = padTop + stepY * cast(float)(i + 1);
            const float rad = (n.stage == TsMatchStage.vector || n.stage == TsMatchStage.kv) ? 20f : 17f;
            out_ ~= CanvasNodeRect(n.id, shortLabel(n.label.length ? n.label : n.filePath, 16),
                cx, cy, rad, false, false, n.stage, n.score, n.depth);
            placed[n.id] = true;
        }
    }

    // Place pruned neighbor branches along a clean lower arc/row.
    struct PrunedNodeInfo { string id; string label; float score; }
    PrunedNodeInfo[] prunedNodes;
    foreach (ref pe; state.prunedEdges)
    {
        if (pe.toId in placed)
            continue;
        placed[pe.toId] = true;
        const lbl = pe.targetLabel.length ? pe.targetLabel : (pe.targetFilePath.length ? pe.targetFilePath : pe.toId);
        prunedNodes ~= PrunedNodeInfo(pe.toId, shortLabel(lbl, 16), pe.score);
    }
    if (prunedNodes.length)
    {
        const float stepX = spanW / cast(float) max(size_t(1), prunedNodes.length);
        foreach (i, ref pn; prunedNodes)
        {
            const float cx = padX + stepX * (cast(float) i + 0.5f);
            out_ ~= CanvasNodeRect(pn.id, pn.label, cx, prunedY, 15f, true, false, TsMatchStage.unspecified, pn.score, 99);
        }
    }

    // Place dimmed structural skeleton nodes (omitted workspace files).
    string[] skelLabels;
    string[] skelIds;
    foreach (ref sk; state.skeleton)
    {
        if (sk.included || sk.pruned || (sk.id in placed))
            continue;
        if (skelIds.length >= 12)
            break;
        placed[sk.id] = true;
        skelIds ~= sk.id;
        skelLabels ~= shortLabel(sk.label.length ? sk.label : sk.filePath, 14);
    }
    if (skelIds.length)
    {
        const float stepX = (w - 80f) / cast(float) max(size_t(1), skelIds.length);
        foreach (i, sid; skelIds)
        {
            const float cx = 40f + stepX * (cast(float) i + 0.5f);
            out_ ~= CanvasNodeRect(sid, skelLabels[i], cx, skelY, 6f, false, true, TsMatchStage.unspecified, 0f, 99);
        }
    }

    return out_;
}

private void drawDashedLine(ref DisplayList list, float x1, float y1, float x2, float y2,
    float strokeW, ColorRgba col, float dashLen = 6f, float gapLen = 4f) @safe nothrow
{
    const float dx = x2 - x1;
    const float dy = y2 - y1;
    const float dist = sqrt(dx * dx + dy * dy);
    if (dist <= 1f)
        return;
    const float ux = dx / dist;
    const float uy = dy / dist;
    float t = 0f;
    while (t < dist)
    {
        const float tEnd = min(dist, t + dashLen);
        list.line(x1 + ux * t, y1 + uy * t, x1 + ux * tEnd, y1 + uy * tEnd, strokeW, col);
        t += dashLen + gapLen;
    }
}

private void drawDashedCircle(ref DisplayList list, float cx, float cy, float radius,
    float strokeW, ColorRgba col, int segs = 12) @safe nothrow
{
    import std.math : PI;
    const float step = (2f * cast(float) PI) / cast(float) segs;
    foreach (i; 0 .. segs)
    {
        const float a0 = step * i;
        const float a1 = a0 + step * 0.58f;
        list.line(cx + cos(a0) * radius, cy + sin(a0) * radius,
            cx + cos(a1) * radius, cy + sin(a1) * radius, strokeW, col);
    }
}

private void drawArrowHead(ref DisplayList list, float x1, float y1, float x2, float y2,
    float size, ColorRgba col) @safe nothrow
{
    const float dx = x2 - x1;
    const float dy = y2 - y1;
    const float dist = sqrt(dx * dx + dy * dy);
    if (dist <= 2f)
        return;
    const float ux = dx / dist;
    const float uy = dy / dist;
    const float px = -uy;
    const float py = ux;
    list.line(x2, y2, x2 - ux * size + px * (size * 0.55f), y2 - uy * size + py * (size * 0.55f), 1.8f, col);
    list.line(x2, y2, x2 - ux * size - px * (size * 0.55f), y2 - uy * size - py * (size * 0.55f), 1.8f, col);
}

private ColorRgba stageColor(TsMatchStage st, const ref ThemeColors c) @safe @nogc pure nothrow
{
    final switch (st)
    {
    case TsMatchStage.vector:
        return c.accent;
    case TsMatchStage.kv:
        return c.warning;
    case TsMatchStage.graph:
        return c.success;
    case TsMatchStage.expanded:
        return ColorRgba.rgb(168, 120, 245);
    case TsMatchStage.unspecified:
        return c.secondaryLabel;
    }
}

private ColorRgba withAlpha(ColorRgba c, ubyte a) @safe @nogc pure nothrow
{
    return ColorRgba(c.r, c.g, c.b, a);
}

/// Interactive Spatial Search-Trace Canvas widget.
Widget TraceCanvas(
    const ref TraceGraphState state,
    CanvasLayoutCache* cache,
    float heightPx,
    void delegate(string nodeId) @safe onHoverNode,
    void delegate(string nodeId, bool isPruned) @safe onClickNode
) @trusted
{
    // Snapshot state arrays for safe closure capture during the paint pass.
    auto snapState = state;
    const focusId = snapState.activeFocusNodeId();
    auto illum = computeConnectedClosure(snapState, focusId);
    const h = max(240f, heightPx);

    auto box = Container()
        .width(Length.percent(100))
        .height(h)
        .focusable(true)
        .cursor(CursorShape.Pointer)
        .onPointer((PointerEvent ev) @safe {
            if (cache is null)
                return;
            CanvasNodeRect hit;
            const bool didHit = cache.hitTest(ev.x, ev.y, hit);
            if (ev.phase == PointerPhase.Move)
            {
                if (onHoverNode !is null)
                    onHoverNode(didHit ? hit.nodeId : "");
            }
            else if (ev.phase == PointerPhase.Down)
            {
                if (didHit && onClickNode !is null)
                    onClickNode(hit.nodeId, hit.pruned);
            }
        });

    return hintCustomPaint(box, (ref DisplayList list, const ref ThemeTokens tokens,
        float x, float y, float bw, float bh) @trusted
    {
        if (bw < 60f || bh < 60f)
            return;
        const c = tokens.colors;

        // Card backdrop & border.
        list.fillRoundedRect(x, y, bw, bh, 10f, c.cardBackground);
        list.strokeRect(x, y, bw, bh, c.cardBorder, 1f, 10f);
        list.clipPush(x + 2f, y + 2f, bw - 4f, bh - 4f);
        scope (exit) list.clipPop();

        // Subtle spatial grid so cluster shapes read cleanly.
        const gridCol = withAlpha(c.separator, 48);
        for (float gx = x + 32f; gx < x + bw; gx += 32f)
            list.line(gx, y, gx, y + bh, 1f, gridCol);
        for (float gy = y + 32f; gy < y + bh; gy += 32f)
            list.line(x, gy, x + bw, gy, 1f, gridCol);

        // Compute layout and persist hit-test cache.
        auto rects = computeSpatialLayout(snapState, bw, bh);
        if (cache !is null)
        {
            cache.originX = x;
            cache.originY = y;
            cache.width = bw;
            cache.height = bh;
            cache.items = rects;
        }

        CanvasNodeRect[string] byId;
        foreach (ref r; rects)
            byId[r.nodeId] = r;

        // Legend bar at top-left.
        float lx = x + 14f;
        const float ly = y + 16f;
        static struct LegItem { string lbl; TsMatchStage st; bool dashed; }
        static immutable LegItem[5] legend = [
            LegItem("Vector Seed", TsMatchStage.vector, false),
            LegItem("KV Exact Ref", TsMatchStage.kv, false),
            LegItem("Active Chain", TsMatchStage.graph, false),
            LegItem("Expanded", TsMatchStage.expanded, false),
            LegItem("Pruned (click)", TsMatchStage.unspecified, true),
        ];
        foreach (li; legend)
        {
            const col = li.dashed ? withAlpha(c.tertiaryLabel, 190) : stageColor(li.st, c);
            if (li.dashed)
                drawDashedCircle(list, lx + 5f, ly, 4.5f, 1.3f, col, 8);
            else
                list.fillCircle(lx + 5f, ly, 4.5f, col);
            list.textRun(lx + 14f, ly + 3.5f, 10f, false, li.lbl, c.secondaryLabel);
            lx += cast(float)(li.lbl.length * 6.2 + 30.0);
        }

        // Faint structural skeleton divider near bottom.
        list.line(x + 16f, y + bh - 46f, x + bw - 16f, y + bh - 46f, 1f, withAlpha(c.separator, 60));
        list.textRun(x + 16f, y + bh - 50f, 9f, false, "Workspace Skeleton (omitted)", withAlpha(c.tertiaryLabel, 160));

        // 1. Draw pruned neighbor edges (dashed + faded with weight score).
        foreach (pi, ref pe; snapState.prunedEdges)
        {
            auto pf = pe.fromId in byId;
            auto pt = pe.toId in byId;
            if (pf is null || pt is null)
                continue;
            const bool active = !illum.hasFocus() || ((pi in illum.litPrunedIndices) !is null);
            const ubyte alpha = active ? 165 : 42;
            const col = withAlpha(c.tertiaryLabel, alpha);
            drawDashedLine(list, x + pf.cx, y + pf.cy, x + pt.cx, y + pt.cy, 1.4f, col, 5f, 4f);
            const float mx = x + (pf.cx + pt.cx) * 0.5f;
            const float my = y + (pf.cy + pt.cy) * 0.5f - 4f;
            list.textRun(mx - 12f, my, 9f, false, format("%.2f", pe.score), withAlpha(c.tertiaryLabel, active ? 210 : 60));
        }

        // 2. Draw active traversed dependency edges (`A -> B -> C -> D`).
        foreach (ei, ref e; snapState.edges)
        {
            auto pf = e.fromId in byId;
            auto pt = e.toId in byId;
            if (pf is null || pt is null)
                continue;
            const bool lit = !illum.hasFocus() || ((ei in illum.litEdgeIndices) !is null);
            const col = lit
                ? withAlpha(c.accent, 235)
                : withAlpha(c.separator, 72);
            const float dx = pt.cx - pf.cx;
            const float dy = pt.cy - pf.cy;
            const float dist = sqrt(dx * dx + dy * dy);
            if (dist <= 2f)
                continue;
            const float ux = dx / dist;
            const float uy = dy / dist;
            const float sx = x + pf.cx + ux * (pf.radius + 2f);
            const float sy = y + pf.cy + uy * (pf.radius + 2f);
            const float ex = x + pt.cx - ux * (pt.radius + 4f);
            const float ey = y + pt.cy - uy * (pt.radius + 4f);
            list.line(sx, sy, ex, ey, lit ? 2.4f : 1.1f, col);
            drawArrowHead(list, sx, sy, ex, ey, lit ? 7.5f : 4.5f, col);
            if (lit)
            {
                const float mx = (sx + ex) * 0.5f;
                const float my = (sy + ey) * 0.5f - 6f;
                list.textRun(mx - 20f, my, 9f, false,
                    tsEdgeLabel(e.kind) ~ " " ~ format("%.2f", e.weight),
                    withAlpha(c.secondaryLabel, 225));
            }
        }

        // 3. Draw nodes (skeleton first, then pruned dashed, then brightly lit).
        foreach (ref r; rects)
        {
            const float cx = x + r.cx;
            const float cy = y + r.cy;
            if (r.skeletonOnly)
            {
                list.fillCircle(cx, cy, r.radius, withAlpha(c.tertiaryLabel, 85));
                list.textRun(cx - cast(float)(r.label.length * 2.5f), cy + 15f, 8.5f, false,
                    r.label, withAlpha(c.tertiaryLabel, 120));
                continue;
            }
            if (r.pruned)
            {
                const bool rel = !illum.hasFocus() || illum.isNodeHighlighted(r.nodeId);
                const ubyte a = rel ? 190 : 75;
                list.fillCircle(cx, cy, r.radius, withAlpha(c.mutedBackground, a));
                drawDashedCircle(list, cx, cy, r.radius, 1.4f, withAlpha(c.tertiaryLabel, a), 12);
                list.textRun(cx - 10f, cy + 3.5f, 9f, false, format("%.2f", r.score), withAlpha(c.secondaryLabel, a));
                list.textRun(cx - cast(float)(r.label.length * 2.8f), cy + r.radius + 12f, 9.5f, false,
                    r.label, withAlpha(c.secondaryLabel, a));
                continue;
            }

            const bool isFocus = focusId.length && r.nodeId == focusId;
            const bool isLit = illum.isNodeHighlighted(r.nodeId);
            const base = stageColor(r.stage, c);
            const ubyte fillA = isLit ? 235 : 58;
            const ubyte ringA = isFocus ? 255 : (isLit ? 210 : 50);

            if (isFocus)
            {
                list.fillCircle(cx, cy, r.radius + 7f, withAlpha(base, 55));
                list.strokeCircle(cx, cy, r.radius + 5f, 2f, withAlpha(base, 255));
            }
            else if (isLit && illum.hasFocus())
            {
                list.fillCircle(cx, cy, r.radius + 3.5f, withAlpha(base, 35));
            }

            list.fillCircle(cx, cy, r.radius, withAlpha(base, fillA));
            list.strokeCircle(cx, cy, r.radius, isFocus ? 2.2f : 1.4f, withAlpha(c.cardBackground, ringA));

            const badge = tsStageBadge(r.stage);
            list.textRun(cx - cast(float)(badge.length * 2.6f), cy + 3.2f, 8.5f, true,
                badge, withAlpha(c.onAccent, isLit ? 245 : 120));
            list.textRun(cx - cast(float)(r.label.length * 2.9f), cy + r.radius + 13f, 10f, isFocus,
                r.label, withAlpha(c.label, isLit ? 240 : 88));
        }
    });
}

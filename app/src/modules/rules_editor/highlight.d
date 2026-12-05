/// Syntax colors for a rule file. The source stays text. It is not rendered.
module modules.rules_editor.highlight;

import dui;
import ui.kit;
import std.string : indexOf, splitLines, strip, stripLeft;

enum Mark
{
    prose,
    strong,
    dim,
    code,
    link,
    comment,
}

struct Piece
{
    string text;
    Mark mark;
}

struct LinePieces
{
    Piece[] pieces;
}

private enum Syntax
{
    plain,
    markdown,
    asciidoc,
}

private struct Scan
{
    bool fence;
    bool htmlComment;
    bool frontMatter;
    string frontDelim;
    bool listing;
}

/// One entry per source line. Joining the pieces gives the line back.
LinePieces[] highlightRules(string text, string path)
{
    const syntax = syntaxFor(path);
    Scan scan;
    LinePieces[] lines;
    bool first = true;
    foreach (line; text.splitLines())
    {
        if (syntax == Syntax.markdown)
            lines ~= highlightMarkdown(line.idup, first, scan);
        else if (syntax == Syntax.asciidoc)
            lines ~= highlightAdoc(line.idup, scan);
        else
            lines ~= lineOf(line.idup, Mark.prose);
        first = false;
    }
    if (!lines.length)
        lines ~= lineOf("", Mark.prose);
    return lines;
}

/// The same source, with headings, code, links, and comments distinguished.
Widget HighlightedSource(string text, string path, size_t maxLines = 400) @trusted
{
    Widget[] rows;
    size_t n;
    foreach (line; highlightRules(text, path))
    {
        if (n++ >= maxLines)
        {
            rows ~= Label("…", LabelStyle.tertiary);
            break;
        }
        Widget[] bits;
        foreach (piece; line.pieces)
        {
            if (!piece.text.length)
                continue;
            auto w = Text(piece.text).fontSize(12);
            if (piece.mark == Mark.strong)
                w = w.bold(true);
            bits ~= hintLabel(w, styleOf(piece.mark));
        }
        if (!bits.length)
            bits ~= Text(" ").fontSize(12);
        rows ~= HStack(bits).spacing(0).alignItems(AlignItems.Center);
    }
    return hintSurface(LongCol(rows, 1).padding(8), SurfaceRole.muted, true);
}

private LabelStyle styleOf(Mark mark)
{
    final switch (mark)
    {
    case Mark.prose:
    case Mark.strong:
        return LabelStyle.body;
    case Mark.code:
    case Mark.link:
        return LabelStyle.secondary;
    case Mark.dim:
    case Mark.comment:
        return LabelStyle.tertiary;
    }
}

private Syntax syntaxFor(string path)
{
    import std.path : extension;
    import std.string : toLower;

    switch (extension(path).toLower)
    {
    case ".md":
    case ".mdc":
    case ".markdown":
        return Syntax.markdown;
    case ".adoc":
    case ".asciidoc":
        return Syntax.asciidoc;
    default:
        return Syntax.plain;
    }
}

private LinePieces lineOf(string text, Mark mark)
{
    if (!text.length && mark == Mark.prose)
        return LinePieces([Piece("", Mark.prose)]);
    return LinePieces([Piece(text, mark)]);
}

private LinePieces highlightMarkdown(string line, bool first, ref Scan scan)
{
    if (first && (line == "---" || line == "+++"))
    {
        scan.frontMatter = true;
        scan.frontDelim = line;
        return lineOf(line, Mark.dim);
    }
    if (scan.frontMatter)
    {
        if (line == scan.frontDelim)
            scan.frontMatter = false;
        return lineOf(line, Mark.dim);
    }
    if (scan.htmlComment)
    {
        auto end = line.indexOf("-->");
        if (end < 0)
            return lineOf(line, Mark.comment);
        scan.htmlComment = false;
        Piece[] parts = [Piece(line[0 .. end + 3], Mark.comment)];
        if (end + 3 < line.length)
            parts ~= highlightMarkdownRest(line[end + 3 .. $]);
        return LinePieces(parts);
    }
    if (scan.fence)
    {
        if (isFence(line))
        {
            scan.fence = false;
            return lineOf(line, Mark.dim);
        }
        return lineOf(line, Mark.code);
    }
    if (isFence(line))
    {
        scan.fence = true;
        return lineOf(line, Mark.dim);
    }
    if (isRule(line))
        return lineOf(line, Mark.dim);
    return LinePieces(withComment(line, scan, &highlightMarkdownRest));
}

private Piece[] highlightMarkdownRest(string line)
{
    size_t hashes;
    while (hashes < line.length && hashes < 6 && line[hashes] == '#')
        hashes++;
    if (hashes > 0 && hashes < line.length && (line[hashes] == ' ' || line[hashes] == '\t'))
    {
        Piece[] parts = [Piece(line[0 .. hashes], Mark.dim)];
        parts ~= inlinePieces(line[hashes .. $], true);
        return parts;
    }

    size_t i;
    while (i < line.length && (line[i] == ' ' || line[i] == '\t'))
        i++;
    size_t q = i;
    while (q < line.length && line[q] == '>')
        q++;
    if (q > i && (q == line.length || line[q] == ' ' || line[q] == '\t'))
    {
        Piece[] parts;
        if (i > 0)
            parts ~= Piece(line[0 .. i], Mark.prose);
        parts ~= Piece(line[i .. q], Mark.dim);
        parts ~= inlinePieces(line[q .. $], false);
        return parts;
    }

    size_t m = i;
    bool listed;
    if (m < line.length && (line[m] == '-' || line[m] == '*' || line[m] == '+')
        && m + 1 < line.length && (line[m + 1] == ' ' || line[m + 1] == '\t'))
    {
        listed = true;
        m++;
    }
    else
    {
        size_t d = m;
        while (d < line.length && line[d] >= '0' && line[d] <= '9')
            d++;
        if (d > m && d < line.length && line[d] == '.'
            && d + 1 < line.length && (line[d + 1] == ' ' || line[d + 1] == '\t'))
        {
            listed = true;
            m = d + 1;
        }
    }
    if (listed)
    {
        Piece[] parts;
        if (i > 0)
            parts ~= Piece(line[0 .. i], Mark.prose);
        parts ~= Piece(line[i .. m], Mark.dim);
        parts ~= inlinePieces(line[m .. $], false);
        return parts;
    }
    return inlinePieces(line, false);
}

private LinePieces highlightAdoc(string line, ref Scan scan)
{
    if (scan.listing)
    {
        if (isDelimiter(line))
        {
            scan.listing = false;
            return lineOf(line, Mark.dim);
        }
        return lineOf(line, Mark.code);
    }
    if (isDelimiter(line))
    {
        scan.listing = true;
        return lineOf(line, Mark.dim);
    }
    auto trimmed = line.stripLeft;
    if (trimmed.length >= 2 && trimmed[0] == '/' && trimmed[1] == '/')
        return lineOf(line, Mark.comment);
    size_t eq;
    while (eq < line.length && line[eq] == '=')
        eq++;
    if (eq > 0 && eq < line.length && (line[eq] == ' ' || line[eq] == '\t'))
    {
        Piece[] parts = [Piece(line[0 .. eq], Mark.dim)];
        parts ~= inlineAdoc(line[eq .. $], true);
        return LinePieces(parts);
    }
    if (line.length > 2 && line[0] == ':' && line.indexOf(':', 1) > 1)
        return lineOf(line, Mark.dim);
    return LinePieces(inlineAdoc(line, false));
}

private Piece[] inlinePieces(string s, bool strongProse)
{
    const prose = strongProse ? Mark.strong : Mark.prose;
    Piece[] parts;
    size_t i;
    while (i < s.length)
    {
        if (s[i] == '`')
        {
            auto end = indexOf(s[i + 1 .. $], '`');
            if (end >= 0)
            {
                size_t j = i + 1 + end;
                push(parts, s[i .. i + 1], Mark.dim);
                push(parts, s[i + 1 .. j], Mark.code);
                push(parts, s[j .. j + 1], Mark.dim);
                i = j + 1;
                continue;
            }
        }
        if (i + 1 < s.length && s[i] == '*' && s[i + 1] == '*')
        {
            size_t j = i + 2;
            while (j + 1 < s.length && !(s[j] == '*' && s[j + 1] == '*'))
                j++;
            if (j + 1 < s.length)
            {
                push(parts, s[i .. i + 2], Mark.dim);
                push(parts, s[i + 2 .. j], Mark.strong);
                push(parts, s[j .. j + 2], Mark.dim);
                i = j + 2;
                continue;
            }
        }
        if (s[i] == '[')
        {
            auto rb = indexOf(s[i + 1 .. $], ']');
            if (rb >= 0)
            {
                size_t bracket = i + 1 + rb;
                if (bracket + 1 < s.length && s[bracket + 1] == '(')
                {
                    auto rp = indexOf(s[bracket + 2 .. $], ')');
                    if (rp >= 0)
                    {
                        size_t end = bracket + 2 + rp;
                        push(parts, s[i .. i + 1], Mark.dim);
                        push(parts, s[i + 1 .. bracket], prose);
                        push(parts, s[bracket .. bracket + 2], Mark.dim);
                        push(parts, s[bracket + 2 .. end], Mark.link);
                        push(parts, s[end .. end + 1], Mark.dim);
                        i = end + 1;
                        continue;
                    }
                }
            }
        }
        size_t j = i + 1;
        while (j < s.length && s[j] != '`' && s[j] != '[' && s[j] != '*')
            j++;
        push(parts, s[i .. j], prose);
        i = j;
    }
    return parts;
}

private Piece[] inlineAdoc(string s, bool strongProse)
{
    const prose = strongProse ? Mark.strong : Mark.prose;
    Piece[] parts;
    size_t i;
    while (i < s.length)
    {
        if (s[i] == '`')
        {
            auto end = indexOf(s[i + 1 .. $], '`');
            if (end >= 0)
            {
                size_t j = i + 1 + end;
                push(parts, s[i .. i + 1], Mark.dim);
                push(parts, s[i + 1 .. j], Mark.code);
                push(parts, s[j .. j + 1], Mark.dim);
                i = j + 1;
                continue;
            }
        }
        if (startsLink(s[i .. $]))
        {
            auto bracket = indexOf(s[i .. $], '[');
            auto close = bracket >= 0 ? indexOf(s[i + bracket .. $], ']') : -1;
            if (bracket > 0 && close > 0)
            {
                size_t b = i + bracket;
                size_t e = i + bracket + close;
                push(parts, s[i .. b], Mark.link);
                push(parts, s[b .. b + 1], Mark.dim);
                push(parts, s[b + 1 .. e], prose);
                push(parts, s[e .. e + 1], Mark.dim);
                i = e + 1;
                continue;
            }
        }
        size_t j = i + 1;
        while (j < s.length && s[j] != '`' && !startsLink(s[j .. $]))
            j++;
        push(parts, s[i .. j], prose);
        i = j;
    }
    return parts;
}

private bool startsLink(string s)
{
    return s.length >= 5 && (s.startsWith("link:") || s.startsWith("http:") || s.startsWith("https:") || s.startsWith("xref:"));
}

private bool startsWith(string s, string prefix)
{
    return s.length >= prefix.length && s[0 .. prefix.length] == prefix;
}

private void push(ref Piece[] parts, string text, Mark mark)
{
    if (text.length)
        parts ~= Piece(text, mark);
}

private Piece[] withComment(string line, ref Scan scan, Piece[] function(string) rest)
{
    auto cmt = line.indexOf("<!--");
    if (cmt < 0)
        return rest(line);
    Piece[] parts;
    if (cmt > 0)
        parts ~= rest(line[0 .. cmt]);
    auto tail = line[cmt .. $];
    auto end = tail.indexOf("-->");
    if (end < 0)
    {
        parts ~= Piece(tail, Mark.comment);
        scan.htmlComment = true;
        return parts;
    }
    parts ~= Piece(tail[0 .. end + 3], Mark.comment);
    if (end + 3 < tail.length)
        parts ~= rest(tail[end + 3 .. $]);
    return parts;
}

private bool isFence(string line)
{
    auto t = line.stripLeft;
    if (t.length < 3)
        return false;
    const c = t[0];
    if (c != '`' && c != '~')
        return false;
    size_t n;
    while (n < t.length && t[n] == c)
        n++;
    return n >= 3;
}

private bool isRule(string line)
{
    auto t = line.strip;
    if (t.length < 3)
        return false;
    const c = t[0];
    if (c != '-' && c != '*' && c != '_')
        return false;
    foreach (ch; t)
        if (ch != c && ch != ' ' && ch != '\t')
            return false;
    return true;
}

private bool isDelimiter(string line)
{
    auto t = line.strip;
    if (t.length < 4)
        return false;
    const c = t[0];
    if (c != '-' && c != '.' && c != '*' && c != '=' && c != '_' && c != '/')
        return false;
    foreach (ch; t)
        if (ch != c)
            return false;
    return true;
}

unittest
{
    auto md = highlightRules("# Title\n\nSee `code` and [a page](general/extra.md).\n", "user.md");
    assert(md.length == 3);
    assert(joinLine(md[0]) == "# Title");
    assert(md[0].pieces[0].mark == Mark.dim);
    assert(md[0].pieces[1].mark == Mark.strong);
    assert(joinLine(md[2]) == "See `code` and [a page](general/extra.md).");
    bool sawCode;
    bool sawLink;
    foreach (p; md[2].pieces)
    {
        if (p.text == "code")
            sawCode = p.mark == Mark.code;
        if (p.text == "general/extra.md")
            sawLink = p.mark == Mark.link;
    }
    assert(sawCode && sawLink);

    auto fenced = highlightRules("```\nkeep `ticks`\n```\n", "notes.md");
    assert(joinLine(fenced[1]) == "keep `ticks`");
    assert(fenced[1].pieces.length == 1);
    assert(fenced[1].pieces[0].mark == Mark.code);

    auto ad = highlightRules("= House\n\n// not a layer\n\n----\nnested\n----\n", "creator.adoc");
    assert(joinLine(ad[0]) == "= House");
    assert(ad[0].pieces[0].mark == Mark.dim);
    assert(ad[0].pieces[1].mark == Mark.strong);
    assert(ad[2].pieces[0].mark == Mark.comment);
    assert(ad[5].pieces[0].text == "nested");
    assert(ad[5].pieces[0].mark == Mark.code);

    auto plain = highlightRules("AGENTS\n", "AGENTS.txt");
    assert(plain[0].pieces[0].mark == Mark.prose);
}
private string joinLine(LinePieces line)
{
    string s;
    foreach (p; line.pieces)
        s ~= p.text;
    return s;
}

/**
 * Native Win32 host for dui/dew: window, input, DPI, and a GDI/DIB renderer.
 *
 * The renderer rasterizes rects, rounded rects, and circles straight into a
 * 32-bit DIB (with anti-aliased corners) and draws text with GDI ClearType, so
 * DevCentr needs no GPU bridge, no FreeType DLL, and no console window.
 */
module ui.host.win32;

version (Windows):

import core.sys.windows.windows;
import core.sync.mutex : Mutex;
import std.algorithm : max, min;
import std.file : exists, thisExePath;
import std.math : sqrt;
import std.path : buildPath, dirName;
import std.utf : toUTF16z;

import dui;
import ui.context;
import ui.kit;
import modules.infra.logging : logError, logInfo, logWarning;

private enum UINT IMAGE_ICON_ = 1;
private enum UINT LR_LOADFROMFILE_ = 0x0010;
private enum UINT LR_DEFAULTSIZE_ = 0x0040;
private enum UINT WM_SETICON_ = 0x0080;
private enum WPARAM ICON_SMALL_ = 0;
private enum WPARAM ICON_BIG_ = 1;

/// Prefer packaged / checkout `vibrato.ico`, then PE resource 1, then stock app icon.
private HICON loadAppIcon(HINSTANCE hInst) @trusted nothrow
{
    try
    {
        const exeDir = dirName(thisExePath());
        foreach (cand; [
            buildPath(exeDir, "vibrato.ico"),
            buildPath(exeDir, "assets", "icons", "vibrato.ico"),
        ])
        {
            if (!exists(cand))
                continue;
            auto h = cast(HICON) LoadImageW(null, cand.toUTF16z, IMAGE_ICON_, 0, 0,
                LR_LOADFROMFILE_ | LR_DEFAULTSIZE_);
            if (h !is null)
                return h;
        }
    }
    catch (Exception)
    {
    }
    auto res = LoadIconW(hInst, MAKEINTRESOURCEW(1));
    if (res !is null)
        return res;
    return LoadIconW(null, IDI_APPLICATION);
}

pragma(lib, "user32");
pragma(lib, "gdi32");
pragma(lib, "advapi32");

private enum UINT WM_APP_RUNQUEUE = WM_APP + 1;
private enum UINT_PTR TIMER_ANIM = 1;
private enum UINT_PTR TIMER_TICK = 2;
private enum UINT WM_DPICHANGED_ = 0x02E0;

// ---------------------------------------------------------------------------
// Fonts + text measure (shared by layout and paint)
// ---------------------------------------------------------------------------

private __gshared HFONT[2][257] gFontCache;
private __gshared HDC gMeasureDc;

private HFONT fontFor(int px, bool bold) @trusted @nogc nothrow
{
    if (px < 1)
        px = 1;
    if (px > 256)
        px = 256;
    auto f = gFontCache[px][bold ? 1 : 0];
    if (f !is null)
        return f;
    f = CreateFontW(-px, 0, 0, 0, bold ? FW_SEMIBOLD : FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, 5 /* CLEARTYPE_QUALITY */, DEFAULT_PITCH | FF_SWISS,
        "Segoe UI"w.ptr);
    gFontCache[px][bold ? 1 : 0] = f;
    return f;
}

/// Decode UTF-8 into a UTF-16 buffer without allocating. Returns units written.
size_t utf8ToUtf16(const(char)[] s, wchar[] outBuf) @trusted @nogc nothrow
{
    size_t o;
    size_t i;
    while (i < s.length && o + 2 < outBuf.length)
    {
        uint c = cast(ubyte) s[i];
        uint cp;
        size_t len = 1;
        if (c < 0x80)
            cp = c;
        else if ((c & 0xE0) == 0xC0 && i + 1 < s.length)
        {
            cp = ((c & 0x1F) << 6) | (s[i + 1] & 0x3F);
            len = 2;
        }
        else if ((c & 0xF0) == 0xE0 && i + 2 < s.length)
        {
            cp = ((c & 0x0F) << 12) | ((s[i + 1] & 0x3F) << 6) | (s[i + 2] & 0x3F);
            len = 3;
        }
        else if ((c & 0xF8) == 0xF0 && i + 3 < s.length)
        {
            cp = ((c & 0x07) << 18) | ((s[i + 1] & 0x3F) << 12) | ((s[i + 2] & 0x3F) << 6) | (s[i + 3] & 0x3F);
            len = 4;
        }
        else
            cp = 0xFFFD;
        i += len;
        if (cp >= 0x10000)
        {
            cp -= 0x10000;
            outBuf[o++] = cast(wchar)(0xD800 + (cp >> 10));
            outBuf[o++] = cast(wchar)(0xDC00 + (cp & 0x3FF));
        }
        else
            outBuf[o++] = cast(wchar) cp;
    }
    return o;
}

float gdiTextMeasure(const(char)[] text, float fontSize, bool bold) @trusted @nogc nothrow
{
    if (!text.length)
        return 0;
    if (gMeasureDc is null)
        return defaultTextMeasure(text, fontSize, bold);
    wchar[4096] buf = void;
    const n = utf8ToUtf16(text, buf[]);
    SelectObject(gMeasureDc, fontFor(cast(int)(fontSize + 0.5f), bold));
    SIZE sz;
    if (!GetTextExtentPoint32W(gMeasureDc, buf.ptr, cast(int) n, &sz))
        return defaultTextMeasure(text, fontSize, bold);
    return cast(float) sz.cx;
}

/// Install GDI-backed text measurement for dew layout.
void installGdiTextMeasure() @trusted
{
    if (gMeasureDc is null)
        gMeasureDc = CreateCompatibleDC(null);
    setTextMeasure(&gdiTextMeasure);
}

// ---------------------------------------------------------------------------
// DIB renderer
// ---------------------------------------------------------------------------

final class GdiBackend : RenderBackend
{
    HDC memDc;
    HBITMAP dib;
    HGDIOBJ oldBmp;
    uint* bits;
    uint width, height;
    HDC target;
    ColorRgba clearColor = ColorRgba(255, 255, 255, 255);
    /// Extra overlay rects in physical px (scroll thumbs).
    ThumbRect[] delegate() @trusted overlays;
    ColorRgba overlayColor = ColorRgba(128, 128, 128, 140);
    float overlayScale = 1;

    private struct Clip
    {
        int x0, y0, x1, y1;
    }

    private Clip[64] clips;
    private size_t clipDepth;
    private int savedDcs;
    private bool gdiPending;
    private float rrX = float.nan, rrY, rrW, rrH, rrR;
    private POINT[512] pathPts;
    private size_t pathLen;

    this() @trusted
    {
        memDc = CreateCompatibleDC(null);
    }

    override void resize(uint w, uint h) @trusted
    {
        if (w == 0)
            w = 1;
        if (h == 0)
            h = 1;
        if (w == width && h == height && dib !is null)
            return;
        if (dib !is null)
        {
            SelectObject(memDc, oldBmp);
            DeleteObject(dib);
            dib = null;
        }
        BITMAPINFO bi;
        bi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
        bi.bmiHeader.biWidth = cast(int) w;
        bi.bmiHeader.biHeight = -cast(int) h;
        bi.bmiHeader.biPlanes = 1;
        bi.bmiHeader.biBitCount = 32;
        bi.bmiHeader.biCompression = BI_RGB;
        void* p;
        dib = CreateDIBSection(memDc, &bi, DIB_RGB_COLORS, &p, null, 0);
        bits = cast(uint*) p;
        oldBmp = SelectObject(memDc, dib);
        width = w;
        height = h;
    }

    override void shutdown() @trusted
    {
        if (dib !is null)
        {
            SelectObject(memDc, oldBmp);
            DeleteObject(dib);
            dib = null;
        }
        if (memDc !is null)
        {
            DeleteDC(memDc);
            memDc = null;
        }
    }

    override void present(ref DisplayList list, uint w, uint h) @trusted
    {
        resize(w, h);
        if (bits is null)
            return;
        clipDepth = 0;
        clips[clipDepth++] = Clip(0, 0, cast(int) width, cast(int) height);
        const bg = pack(clearColor);
        bits[0 .. cast(size_t) width * height] = bg;
        SetBkMode(memDc, TRANSPARENT);
        SetTextAlign(memDc, TA_BASELINE | TA_LEFT | TA_NOUPDATECP);
        rrX = float.nan;

        foreach (ref cmd; list.cmds)
        {
            final switch (cmd.op)
            {
            case DrawOp.FillRect:
                flushGdi();
                coverRect(cmd.x, cmd.y, cmd.w, cmd.h, 0, 0, cmd.color);
                rrX = float.nan;
                break;
            case DrawOp.FillRoundedRect:
                flushGdi();
                coverRect(cmd.x, cmd.y, cmd.w, cmd.h, cmd.param, 0, cmd.color);
                rrX = cmd.x;
                rrY = cmd.y;
                rrW = cmd.w;
                rrH = cmd.h;
                rrR = cmd.param;
                break;
            case DrawOp.StrokeRect:
                {
                    flushGdi();
                    float r = 0;
                    if (rrX == rrX && near(rrX, cmd.x) && near(rrY, cmd.y) && near(rrW, cmd.w) && near(rrH, cmd.h))
                        r = rrR;
                    const sw = cmd.param > 0 ? cmd.param : 1;
                    coverRect(cmd.x, cmd.y, cmd.w, cmd.h, r, sw, cmd.color);
                }
                break;
            case DrawOp.FillCircle:
                flushGdi();
                coverRect(cmd.x - cmd.param, cmd.y - cmd.param, cmd.param * 2, cmd.param * 2, cmd.param, 0, cmd.color);
                break;
            case DrawOp.TextRun:
                drawText(cmd);
                break;
            case DrawOp.ClipPush:
                pushClip(cast(int)(cmd.x), cast(int)(cmd.y), cast(int)(cmd.x + cmd.w + 0.999f),
                    cast(int)(cmd.y + cmd.h + 0.999f));
                break;
            case DrawOp.ClipPop:
                popClip();
                break;
            case DrawOp.PathBegin:
                pathLen = 0;
                break;
            case DrawOp.PathMoveTo:
            case DrawOp.PathLineTo:
                if (pathLen < pathPts.length)
                    pathPts[pathLen++] = POINT(cast(int) cmd.x, cast(int) cmd.y);
                break;
            case DrawOp.PathClose:
                break;
            case DrawOp.PathFill:
            case DrawOp.PathStroke:
                drawPath(cmd);
                break;
            case DrawOp.ImageBlit:
                flushGdi();
                blit(cmd);
                break;
            }
        }
        while (clipDepth > 1)
            popClip();
        if (overlays !is null)
        {
            flushGdi();
            foreach (t; overlays())
                coverRect(t.x * overlayScale, t.y * overlayScale, t.w * overlayScale,
                    t.h * overlayScale, t.w * overlayScale * 0.5f, 0, overlayColor);
        }
        GdiFlush();
        if (target !is null)
            BitBlt(target, 0, 0, cast(int) width, cast(int) height, memDc, 0, 0, SRCCOPY);
    }

    private static bool near(float a, float b) @safe @nogc pure nothrow
    {
        const d = a - b;
        return d < 0.75f && d > -0.75f;
    }

    private static uint pack(ColorRgba c) @safe @nogc pure nothrow
    {
        return (cast(uint) c.r << 16) | (cast(uint) c.g << 8) | c.b;
    }

    private void flushGdi() @trusted @nogc nothrow
    {
        if (gdiPending)
        {
            GdiFlush();
            gdiPending = false;
        }
    }

    private void pushClip(int x0, int y0, int x1, int y1) @trusted @nogc nothrow
    {
        if (clipDepth >= clips.length)
            return;
        auto p = clips[clipDepth - 1];
        clips[clipDepth++] = Clip(max(p.x0, x0), max(p.y0, y0), min(p.x1, x1), min(p.y1, y1));
        SaveDC(memDc);
        savedDcs++;
        IntersectClipRect(memDc, x0, y0, x1, y1);
    }

    private void popClip() @trusted @nogc nothrow
    {
        if (clipDepth > 1)
            clipDepth--;
        if (savedDcs > 0)
        {
            RestoreDC(memDc, -1);
            savedDcs--;
            SetBkMode(memDc, TRANSPARENT);
            SetTextAlign(memDc, TA_BASELINE | TA_LEFT | TA_NOUPDATECP);
        }
    }

    private void blend(size_t idx, ColorRgba c, float cov) @trusted @nogc nothrow
    {
        const a = cast(int)(c.a * cov + 0.5f);
        if (a <= 0)
            return;
        if (a >= 255)
        {
            bits[idx] = pack(c);
            return;
        }
        const d = bits[idx];
        const dr = (d >> 16) & 0xFF, dg = (d >> 8) & 0xFF, db = d & 0xFF;
        const r = (c.r * a + dr * (255 - a)) / 255;
        const g = (c.g * a + dg * (255 - a)) / 255;
        const b = (c.b * a + db * (255 - a)) / 255;
        bits[idx] = (r << 16) | (g << 8) | b;
    }

    /// Rounded-rect coverage; `ring > 0` draws only a border of that width.
    private void coverRect(float x, float y, float w, float h, float r, float ring, ColorRgba c) @trusted @nogc nothrow
    {
        if (w <= 0 || h <= 0 || c.a == 0)
            return;
        r = max(0f, min(r, min(w, h) * 0.5f));
        const cl = clips[clipDepth - 1];
        const x0 = max(cl.x0, cast(int) x);
        const y0 = max(cl.y0, cast(int) y);
        const x1 = min(cl.x1, cast(int)(x + w + 0.999f));
        const y1 = min(cl.y1, cast(int)(y + h + 0.999f));
        if (x0 >= x1 || y0 >= y1)
            return;
        const ir = max(0f, r - ring);
        foreach (py; y0 .. y1)
        {
            const fy = py + 0.5f;
            const size_t row = cast(size_t) py * width;
            foreach (px; x0 .. x1)
            {
                const fx = px + 0.5f;
                float cov = rrCoverage(fx, fy, x, y, w, h, r);
                if (ring > 0)
                    cov -= rrCoverage(fx, fy, x + ring, y + ring, w - ring * 2, h - ring * 2, ir);
                if (cov > 0.002f)
                    blend(row + px, c, cov > 1 ? 1 : cov);
            }
        }
    }

    private static float rrCoverage(float fx, float fy, float x, float y, float w, float h, float r) @safe @nogc pure nothrow
    {
        if (w <= 0 || h <= 0)
            return 0;
        // Horizontal / vertical edge coverage (box filter).
        float cx = clamp01(fx - x + 0.5f) * clamp01(x + w - fx + 0.5f);
        float cy = clamp01(fy - y + 0.5f) * clamp01(y + h - fy + 0.5f);
        float cov = cx * cy;
        if (r <= 0.5f || cov <= 0)
            return cov;
        const ccx = fx < x + r ? x + r : (fx > x + w - r ? x + w - r : fx);
        const ccy = fy < y + r ? y + r : (fy > y + h - r ? y + h - r : fy);
        if (ccx == fx || ccy == fy)
            return cov;
        const dx = fx - ccx, dy = fy - ccy;
        const d = sqrt(dx * dx + dy * dy);
        return min(cov, clamp01(r - d + 0.5f));
    }

    private static float clamp01(float v) @safe @nogc pure nothrow
    {
        return v < 0 ? 0 : (v > 1 ? 1 : v);
    }

    private void drawText(ref DrawCmd cmd) @trusted @nogc nothrow
    {
        if (!cmd.text.length)
            return;
        wchar[4096] buf = void;
        const n = utf8ToUtf16(cmd.text, buf[]);
        SelectObject(memDc, fontFor(cast(int)(cmd.fontSize + 0.5f), cmd.bold));
        SetTextColor(memDc, RGB(cmd.color.r, cmd.color.g, cmd.color.b));
        TextOutW(memDc, cast(int)(cmd.x + 0.5f), cast(int)(cmd.y + 0.5f), buf.ptr, cast(int) n);
        gdiPending = true;
    }

    private void drawPath(ref DrawCmd cmd) @trusted @nogc nothrow
    {
        if (pathLen < 2)
            return;
        const col = RGB(cmd.color.r, cmd.color.g, cmd.color.b);
        auto pen = CreatePen(PS_SOLID, max(1, cast(int)(cmd.param + 0.5f)), col);
        auto oldPen = SelectObject(memDc, pen);
        if (cmd.op == DrawOp.PathFill)
        {
            auto br = CreateSolidBrush(col);
            auto oldBr = SelectObject(memDc, br);
            Polygon(memDc, pathPts.ptr, cast(int) pathLen);
            SelectObject(memDc, oldBr);
            DeleteObject(br);
        }
        else
            Polyline(memDc, pathPts.ptr, cast(int) pathLen);
        SelectObject(memDc, oldPen);
        DeleteObject(pen);
        gdiPending = true;
    }

    private void blit(ref DrawCmd cmd) @trusted @nogc nothrow
    {
        const src = cmd.pixels;
        if (!src.length || !cmd.srcW || !cmd.srcH || src.length < cast(size_t) cmd.srcW * cmd.srcH * 4)
            return;
        const cl = clips[clipDepth - 1];
        const x0 = max(cl.x0, cast(int) cmd.x), y0 = max(cl.y0, cast(int) cmd.y);
        const x1 = min(cl.x1, cast(int)(cmd.x + cmd.w)), y1 = min(cl.y1, cast(int)(cmd.y + cmd.h));
        foreach (py; y0 .. y1)
        {
            const sy = cast(uint)((py - cmd.y + 0.5f) * cmd.srcH / cmd.h);
            if (sy >= cmd.srcH)
                continue;
            foreach (px; x0 .. x1)
            {
                const sx = cast(uint)((px - cmd.x + 0.5f) * cmd.srcW / cmd.w);
                if (sx >= cmd.srcW)
                    continue;
                const si = (cast(size_t) sy * cmd.srcW + sx) * 4;
                blend(cast(size_t) py * width + px, ColorRgba(src[si], src[si + 1], src[si + 2], src[si + 3]), 1);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// System helpers
// ---------------------------------------------------------------------------

/// True when Windows apps are set to dark mode (Settings > Personalization > Colors).
bool systemPrefersDark() @trusted nothrow
{
    DWORD value = 1;
    DWORD size = DWORD.sizeof;
    enum RRF_RT_REG_DWORD = 0x00000010;
    auto rc = RegGetValueW(HKEY_CURRENT_USER,
        "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"w.ptr,
        "AppsUseLightTheme"w.ptr, RRF_RT_REG_DWORD, null, &value, &size);
    if (rc != ERROR_SUCCESS)
        return false;
    return value == 0;
}

extern (Windows) nothrow @nogc
{
    alias SetDpiCtxFn = BOOL function(HANDLE);
    alias GetDpiForWindowFn = UINT function(HWND);
    alias DwmSetAttrFn = HRESULT function(HWND, DWORD, const(void)*, DWORD);
    LONG RegGetValueW(HKEY, LPCWSTR, LPCWSTR, DWORD, LPDWORD, PVOID, LPDWORD);
    BOOL SetProcessDPIAware();
    ulong GetTickCount64();
}

private void enablePerMonitorDpi() @trusted nothrow
{
    auto user32 = GetModuleHandleW("user32.dll"w.ptr);
    if (user32 is null)
        return;
    auto fn = cast(SetDpiCtxFn) GetProcAddress(user32, "SetProcessDpiAwarenessContext");
    if (fn !is null)
        fn(cast(HANDLE) cast(ptrdiff_t)-4); // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
    else
        SetProcessDPIAware();
}

private float dpiScaleFor(HWND hwnd) @trusted nothrow
{
    auto user32 = GetModuleHandleW("user32.dll"w.ptr);
    if (user32 !is null)
    {
        auto fn = cast(GetDpiForWindowFn) GetProcAddress(user32, "GetDpiForWindow");
        if (fn !is null && hwnd !is null)
        {
            const dpi = fn(hwnd);
            if (dpi > 0)
                return dpi / 96.0f;
        }
    }
    auto dc = GetDC(null);
    const dpi = GetDeviceCaps(dc, LOGPIXELSX);
    ReleaseDC(null, dc);
    return dpi > 0 ? dpi / 96.0f : 1.0f;
}

private void setDarkTitleBar(HWND hwnd, bool dark) @trusted nothrow
{
    auto dwm = LoadLibraryW("dwmapi.dll"w.ptr);
    if (dwm is null)
        return;
    auto fn = cast(DwmSetAttrFn) GetProcAddress(dwm, "DwmSetWindowAttribute");
    if (fn !is null)
    {
        BOOL v = dark ? TRUE : FALSE;
        fn(hwnd, 20, &v, BOOL.sizeof); // DWMWA_USE_IMMERSIVE_DARK_MODE
    }
}

private string keyName(WPARAM vk) @safe pure nothrow
{
    switch (vk)
    {
    case VK_TAB:
        return "Tab";
    case VK_RETURN:
        return "Enter";
    case VK_BACK:
        return "Backspace";
    case VK_ESCAPE:
        return "Escape";
    case VK_DELETE:
        return "Delete";
    case VK_LEFT:
        return "ArrowLeft";
    case VK_RIGHT:
        return "ArrowRight";
    case VK_UP:
        return "ArrowUp";
    case VK_DOWN:
        return "ArrowDown";
    case VK_HOME:
        return "Home";
    case VK_END:
        return "End";
    case VK_PRIOR:
        return "PageUp";
    case VK_NEXT:
        return "PageDown";
    case VK_F5:
        return "F5";
    default:
        return null;
    }
}

// ---------------------------------------------------------------------------
// Host
// ---------------------------------------------------------------------------

private __gshared Win32Host gWin32Host;

final class Win32Host : UiHost
{
    DuiApp* app;
    HWND hwnd;
    GdiBackend backend;
    float scale = 1;
    float lastX = -1, lastY = -1;
    bool buttonHeld;
    NodeId downNode;
    wchar pendingHigh;
    /// Called every ~500 ms on the UI thread (polling panels).
    void delegate() onTick;
    /// Called before keys reach dew (return true to swallow), e.g. Escape closes dialogs.
    bool delegate(KeyEvent) onKeyPre;
    /// Called when Windows switches between light and dark app mode.
    void delegate(bool dark) onSystemTheme;

    /// >0 while a click/key handler runs (it may open a nested MessageBox loop);
    /// paints then reuse the last frame instead of rebuilding the tree under it.
    private int dispatchDepth;
    private Mutex qLock;
    private void delegate()[] queue;
    private ulong lastFrameTick;

    this(DuiApp* app) @trusted
    {
        this.app = app;
        qLock = new Mutex();
        backend = new GdiBackend();
        gWin32Host = this;
    }

    /// Create and show the main window. Returns false on failure (logged).
    bool create(string title, int logicalW, int logicalH) @trusted
    {
        enablePerMonitorDpi();
        installGdiTextMeasure();
        auto hInst = GetModuleHandleW(null);
        WNDCLASSEXW wc;
        wc.cbSize = WNDCLASSEXW.sizeof;
        wc.style = CS_HREDRAW | CS_VREDRAW | CS_DBLCLKS;
        wc.lpfnWndProc = &wndProc;
        wc.hInstance = hInst;
        wc.hCursor = LoadCursorW(null, IDC_ARROW);
        wc.hIcon = loadAppIcon(hInst);
        wc.hIconSm = wc.hIcon;
        wc.hbrBackground = null;
        wc.lpszClassName = "DevCentrVibratoMainWindow"w.ptr;
        if (!RegisterClassExW(&wc))
        {
            logError("RegisterClassExW failed: " ~ errText());
            return false;
        }
        const sysScale = dpiScaleFor(null);
        const w = cast(int)(logicalW * sysScale);
        const h = cast(int)(logicalH * sysScale);
        RECT wa;
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &wa, 0);
        const ww = min(w, wa.right - wa.left);
        const wh = min(h, wa.bottom - wa.top);
        const x = wa.left + (wa.right - wa.left - ww) / 2;
        const y = wa.top + (wa.bottom - wa.top - wh) / 2;
        hwnd = CreateWindowExW(0, "DevCentrVibratoMainWindow"w.ptr, title.toUTF16z, WS_OVERLAPPEDWINDOW,
            x, y, ww, wh, null, null, hInst, null);
        if (hwnd is null)
        {
            logError("CreateWindowExW failed: " ~ errText());
            return false;
        }
        if (wc.hIcon !is null)
        {
            SendMessageW(hwnd, WM_SETICON_, ICON_BIG_, cast(LPARAM) wc.hIcon);
            SendMessageW(hwnd, WM_SETICON_, ICON_SMALL_, cast(LPARAM) wc.hIcon);
        }
        scale = dpiScaleFor(hwnd);
        backend.overlayScale = scale;
        backend.overlays = () @trusted { return scrollThumbs(app.dew.ui.store); };
        app.dew.backend = backend;
        syncSize();
        SetTimer(hwnd, TIMER_TICK, 500, null);
        return true;
    }

    void show() @trusted
    {
        ShowWindow(hwnd, SW_SHOWNORMAL);
        UpdateWindow(hwnd);
        logInfo("Main window shown.");
    }

    /// Standard message loop. Returns the WM_QUIT exit code.
    int run() @trusted
    {
        MSG msg;
        while (GetMessageW(&msg, null, 0, 0) > 0)
        {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        return cast(int) msg.wParam;
    }

    // --- UiHost --------------------------------------------------------------

    void message(string title, string body) @trusted
    {
        MessageBoxW(hwnd, body.toUTF16z, title.toUTF16z, MB_OK | MB_ICONINFORMATION);
        invalidate();
    }

    bool confirm(string title, string body) @trusted
    {
        const r = MessageBoxW(hwnd, body.toUTF16z, title.toUTF16z, MB_YESNO | MB_ICONQUESTION);
        invalidate();
        return r == IDYES;
    }

    void requestRebuild() @trusted nothrow
    {
        app.requestRebuild();
        invalidate();
    }

    void post(void delegate() dg) @trusted nothrow
    {
        try
        {
            synchronized (qLock)
                queue ~= dg;
        }
        catch (Exception)
            return;
        if (hwnd !is null)
            PostMessageW(hwnd, WM_APP_RUNQUEUE, 0, 0);
    }

    void setClipboard(string text) @trusted
    {
        import std.utf : toUTF16;

        if (!OpenClipboard(hwnd))
            return;
        scope (exit)
            CloseClipboard();
        EmptyClipboard();
        auto w = toUTF16(text) ~ '\0';
        auto mem = GlobalAlloc(GMEM_MOVEABLE, w.length * wchar.sizeof);
        if (mem is null)
            return;
        auto p = cast(wchar*) GlobalLock(mem);
        p[0 .. w.length] = w[];
        GlobalUnlock(mem);
        SetClipboardData(CF_UNICODETEXT, mem);
    }

    float viewportWidth() @trusted nothrow
    {
        return app.dew.width;
    }

    float viewportHeight() @trusted nothrow
    {
        return app.dew.height;
    }

    void themeChanged(bool dark) @trusted nothrow
    {
        if (hwnd !is null)
            setDarkTitleBar(hwnd, dark);
        if (hwnd !is null)
            SetTimer(hwnd, TIMER_ANIM, 16, null);
        invalidate();
    }

    // --- internals ---------------------------------------------------------------

    void invalidate() @trusted nothrow
    {
        if (hwnd !is null)
            InvalidateRect(hwnd, null, FALSE);
    }

    private static string errText() @trusted nothrow
    {
        import std.conv : to;

        try
            return "error " ~ to!string(GetLastError());
        catch (Exception)
            return "error";
    }

    private void syncSize() @trusted
    {
        RECT rc;
        GetClientRect(hwnd, &rc);
        const pw = max(1, rc.right - rc.left);
        const ph = max(1, rc.bottom - rc.top);
        app.dew.syncFromFramebuffer(pw, ph, ScaleFactor.uniform(scale));
        app.requestRebuild();
    }

    private void runQueue() @trusted
    {
        void delegate()[] items;
        synchronized (qLock)
        {
            items = queue;
            queue = null;
        }
        foreach (dg; items)
        {
            try
                dg();
            catch (Exception e)
                logError("UI task failed: " ~ e.msg);
        }
        if (items.length)
        {
            app.requestRebuild();
            invalidate();
        }
    }

    private void layoutForInput() @trusted
    {
        if (app.needsRebuild)
        {
            app.rebuild();
            fixIntrinsicSizes(app.dew.ui.store, app.dew.root);
            layoutTree(app.dew.ui.store, app.dew.root, app.dew.width, app.dew.height);
            if (clampScrollAreas(app.dew.ui.store))
                layoutTree(app.dew.ui.store, app.dew.root, app.dew.width, app.dew.height);
            if (lastX >= 0)
                app.pointer(mouseMove(lastX, lastY));
        }
    }

    private void paint() @trusted
    {
        PAINTSTRUCT ps;
        auto dc = BeginPaint(hwnd, &ps);
        scope (exit)
            EndPaint(hwnd, &ps);
        if (dispatchDepth > 0)
        {
            if (backend.bits !is null)
                BitBlt(dc, 0, 0, cast(int) backend.width, cast(int) backend.height, backend.memDc, 0, 0, SRCCOPY);
            return;
        }
        try
        {
            layoutForInput();
            const t = GetTickCount64();
            const dt = lastFrameTick ? cast(float)(t - lastFrameTick) : 16f;
            lastFrameTick = t;
            backend.clearColor = app.theme.current.colors.windowBackground;
            backend.overlayColor = app.theme.current.colors.tertiaryLabel;
            backend.target = dc;
            app.frame(app.theme.animating ? (dt > 64 ? 64 : dt) : 0);
            backend.target = null;
            if (!app.theme.animating)
                KillTimer(hwnd, TIMER_ANIM);
        }
        catch (Throwable e)
        {
            logError("Paint failed: " ~ e.msg);
        }
    }

    private void onPointer(PointerEvent ev) @trusted
    {
        layoutForInput();
        lastX = ev.x;
        lastY = ev.y;
        const prevHover = app.hoveredNode;
        if (ev.phase == PointerPhase.Down)
            downNode = hitInteractive(app.dew.ui.store, app.dew.root, ev.x, ev.y, ev);
        dispatchDepth++;
        scope (exit)
            dispatchDepth--;
        app.pointer(ev);
        if (ev.phase == PointerPhase.Up)
        {
            // dew only fires onClick for Button/CheckBox; route clicks on other clickable nodes.
            auto hit = hitInteractive(app.dew.ui.store, app.dew.root, ev.x, ev.y, ev);
            if (hit.valid && hit == downNode)
            {
                auto kind = app.dew.ui.store[hit].kind;
                auto click = app.dew.ui.store[hit].onClick;
                if (kind != NodeKind.Button && kind != NodeKind.CheckBox && click !is null)
                    click();
            }
            downNode = NodeId.init;
            app.requestRebuild();
            invalidate();
        }
        else if (ev.phase == PointerPhase.Down || app.hoveredNode != prevHover)
            invalidate();
    }

    private void onKey(KeyEvent ev) @trusted
    {
        layoutForInput();
        dispatchDepth++;
        scope (exit)
            dispatchDepth--;
        if (onKeyPre !is null && onKeyPre(ev))
        {
            app.requestRebuild();
            invalidate();
            return;
        }
        app.key(ev);
        app.requestRebuild();
        invalidate();
    }

    private void pasteClipboard() @trusted
    {
        import std.utf : toUTF8;

        if (!IsClipboardFormatAvailable(CF_UNICODETEXT) || !OpenClipboard(hwnd))
            return;
        string text;
        {
            scope (exit)
                CloseClipboard();
            auto h = GetClipboardData(CF_UNICODETEXT);
            if (h is null)
                return;
            auto p = cast(wchar*) GlobalLock(h);
            if (p is null)
                return;
            size_t n;
            while (p[n] != 0)
                n++;
            text = toUTF8(p[0 .. n]);
            GlobalUnlock(h);
        }
        import std.utf : byDchar;
        import std.conv : to;

        dispatchDepth++;
        scope (exit)
            dispatchDepth--;
        foreach (dchar c; text)
        {
            if (c == '\r')
                continue;
            if (c == '\n')
            {
                app.key(keyDown("Enter"));
                continue;
            }
            if (c < 32)
                continue;
            app.key(keyDown(to!string(c)));
        }
        app.requestRebuild();
        invalidate();
    }

    private bool setCursorForHover() @trusted
    {
        auto id = app.hoveredNode;
        LPCWSTR cur = IDC_ARROW;
        if (id.valid && id.index < app.dew.ui.store.length)
        {
            const k = app.dew.ui.store[id].kind;
            if (k == NodeKind.TextField)
                cur = IDC_IBEAM;
            else
                cur = IDC_HAND;
        }
        SetCursor(LoadCursorW(null, cur));
        return true;
    }

    package LRESULT handle(UINT msg, WPARAM wp, LPARAM lp) @trusted
    {
        switch (msg)
        {
        case WM_PAINT:
            paint();
            return 0;
        case WM_ERASEBKGND:
            return 1;
        case WM_SIZE:
            if (app !is null && wp != SIZE_MINIMIZED)
            {
                syncSize();
                invalidate();
            }
            return 0;
        case WM_DPICHANGED_:
            {
                scale = HIWORD(wp) / 96.0f;
                backend.overlayScale = scale;
                auto r = cast(RECT*) lp;
                SetWindowPos(hwnd, null, r.left, r.top, r.right - r.left, r.bottom - r.top,
                    SWP_NOZORDER | SWP_NOACTIVATE);
                syncSize();
                invalidate();
            }
            return 0;
        case WM_MOUSEMOVE:
            {
                if (!buttonHeld)
                {
                    TRACKMOUSEEVENT tme;
                    tme.cbSize = TRACKMOUSEEVENT.sizeof;
                    tme.dwFlags = TME_LEAVE;
                    tme.hwndTrack = hwnd;
                    TrackMouseEvent(&tme);
                }
                const x = cast(short) LOWORD(lp) / scale;
                const y = cast(short) HIWORD(lp) / scale;
                onPointer(mouseMove(x, y, buttonHeld));
            }
            return 0;
        case WM_MOUSELEAVE:
            app.hoveredNode = NodeId.init;
            lastX = lastY = -1;
            invalidate();
            return 0;
        case WM_LBUTTONDOWN:
        case WM_LBUTTONDBLCLK:
            SetCapture(hwnd);
            buttonHeld = true;
            onPointer(mouseDown(cast(short) LOWORD(lp) / scale, cast(short) HIWORD(lp) / scale));
            return 0;
        case WM_LBUTTONUP:
            ReleaseCapture();
            buttonHeld = false;
            onPointer(mouseUp(cast(short) LOWORD(lp) / scale, cast(short) HIWORD(lp) / scale));
            return 0;
        case WM_MOUSEWHEEL:
            {
                POINT pt = POINT(cast(short) LOWORD(lp), cast(short) HIWORD(lp));
                ScreenToClient(hwnd, &pt);
                const delta = cast(short) HIWORD(wp);
                layoutForInput();
                if (wheelScroll(app.dew.ui.store, pt.x / scale, pt.y / scale, -delta / 120.0f * 48f))
                {
                    app.requestRebuild();
                    invalidate();
                }
            }
            return 0;
        case WM_SETCURSOR:
            if (LOWORD(lp) == HTCLIENT)
                return setCursorForHover() ? 1 : 0;
            break;
        case WM_KEYDOWN:
        case WM_SYSKEYDOWN:
            {
                const ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                const shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
                const alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
                if (ctrl && wp == 'V')
                {
                    pasteClipboard();
                    return 0;
                }
                auto name = keyName(wp);
                if (name !is null)
                {
                    KeyEvent ev;
                    ev.key = name;
                    ev.phase = (lp & (1 << 30)) ? KeyPhase.Repeat : KeyPhase.Down;
                    ev.shift = shift;
                    ev.ctrl = ctrl;
                    ev.alt = alt;
                    if (ev.phase == KeyPhase.Repeat && name == "Backspace")
                        ev.phase = KeyPhase.Down; // dew fields only edit on Down
                    onKey(ev);
                    return 0;
                }
            }
            break;
        case WM_CHAR:
            {
                const wc = cast(wchar) wp;
                if (wc >= 0xD800 && wc < 0xDC00)
                {
                    pendingHigh = wc;
                    return 0;
                }
                dchar c = wc;
                if (wc >= 0xDC00 && wc < 0xE000 && pendingHigh)
                {
                    c = 0x10000 + ((pendingHigh - 0xD800) << 10) + (wc - 0xDC00);
                    pendingHigh = 0;
                }
                if (c < 32 || c == 127)
                    return 0;
                import std.conv : to;

                KeyEvent ev;
                ev.key = to!string(c);
                ev.phase = KeyPhase.Down;
                onKey(ev);
            }
            return 0;
        case WM_TIMER:
            if (wp == TIMER_ANIM)
            {
                if (app.theme.animating)
                    invalidate();
                else
                    KillTimer(hwnd, TIMER_ANIM);
            }
            else if (wp == TIMER_TICK && onTick !is null)
            {
                try
                    onTick();
                catch (Exception e)
                    logWarning("Tick failed: " ~ e.msg);
            }
            return 0;
        case WM_APP_RUNQUEUE:
            runQueue();
            return 0;
        case WM_SETTINGCHANGE:
            if (lp != 0)
            {
                auto s = cast(const(wchar)*) lp;
                size_t n;
                while (s[n] != 0 && n < 64)
                    n++;
                if (s[0 .. n] == "ImmersiveColorSet"w && onSystemTheme !is null)
                    onSystemTheme(systemPrefersDark());
            }
            break;
        case WM_GETMINMAXINFO:
            {
                auto mmi = cast(MINMAXINFO*) lp;
                mmi.ptMinTrackSize.x = cast(int)(720 * scale);
                mmi.ptMinTrackSize.y = cast(int)(480 * scale);
            }
            return 0;
        case WM_CLOSE:
            DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            KillTimer(hwnd, TIMER_TICK);
            PostQuitMessage(0);
            return 0;
        default:
            break;
        }
        return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

private extern (Windows) LRESULT wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) nothrow
{
    try
    {
        auto host = gWin32Host;
        if (host !is null && (host.hwnd is null || host.hwnd == hwnd))
        {
            if (host.hwnd is null)
                host.hwnd = hwnd;
            return host.handle(msg, wp, lp);
        }
    }
    catch (Throwable e)
    {
        try
            logError("Window procedure error: " ~ e.msg);
        catch (Exception)
        {
        }
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

/**
 * Full-window modal pages (replacement for dlangui dialogs).
 *
 * dui's `Dialog` is an inline overlay; DevCentr dialogs are large forms, so the
 * shell renders the top modal in place of the main content with a header bar,
 * a Close button, and its own scroll area.
 */
module ui.modal;

import dui;
import ui.context : uiRebuild;

abstract class Modal
{
    string title;

    this(string title) @safe
    {
        this.title = title;
    }

    /// Modal body (inside a scroll area).
    abstract Widget build() @trusted;

    /// Extra buttons for the header bar (right side, before Close).
    Widget[] actions() @trusted
    {
        return null;
    }

    /// Periodic tick (~500 ms) while this modal is on top; return true to rebuild.
    bool tick() @trusted
    {
        return false;
    }

    /// Called after the modal is removed from the stack.
    void closed() @trusted
    {
    }
}

/// Modal backed by delegates (quick dialogs).
final class FnModal : Modal
{
    Widget delegate() @trusted body_;
    Widget[] delegate() @trusted actions_;

    this(string title, Widget delegate() @trusted body_, Widget[] delegate() @trusted actions_ = null) @safe
    {
        super(title);
        this.body_ = body_;
        this.actions_ = actions_;
    }

    override Widget build() @trusted
    {
        return body_();
    }

    override Widget[] actions() @trusted
    {
        return actions_ !is null ? actions_() : null;
    }
}

private __gshared Modal[] gModals;

void pushModal(Modal m) @trusted
{
    gModals ~= m;
    uiRebuild();
}

/// Close the top modal.
void closeModal() @trusted
{
    if (!gModals.length)
        return;
    auto m = gModals[$ - 1];
    gModals = gModals[0 .. $ - 1];
    m.closed();
    uiRebuild();
}

/// Close a specific modal (and anything stacked above it).
void closeModal(Modal m) @trusted
{
    foreach_reverse (i, x; gModals)
    {
        if (x is m)
        {
            while (gModals.length > i)
                closeModal();
            return;
        }
    }
}

Modal topModal() @trusted nothrow
{
    return gModals.length ? gModals[$ - 1] : null;
}

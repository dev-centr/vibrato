/**
 * DevCentr executables are linked as Windows GUI-subsystem programs so they
 * never flash a console window. When started from a terminal, re-attach to the
 * parent console so CLI output (help text, JSON) is still visible. When the
 * caller redirected stdout/stderr (pipes), the inherited handles are kept.
 */
module modules.infra.console_attach;

/// Attach stdio to the parent console when no handles were inherited.
void attachParentConsoleIfAny() @trusted nothrow
{
    version (Windows)
    {
        import core.sys.windows.windows;
        import std.stdio : stdout, stderr, stdin;

        enum DWORD ATTACH_PARENT_PROCESS_ = cast(DWORD)-1;
        auto outH = GetStdHandle(STD_OUTPUT_HANDLE);
        if (outH !is null && outH != INVALID_HANDLE_VALUE)
            return; // redirected (pipe/file) or already has a console
        if (!AttachConsole(ATTACH_PARENT_PROCESS_))
            return;
        try
        {
            stdout.reopen("CONOUT$", "w");
            stderr.reopen("CONOUT$", "w");
            stdin.reopen("CONIN$", "r");
        }
        catch (Exception)
        {
        }
    }
}

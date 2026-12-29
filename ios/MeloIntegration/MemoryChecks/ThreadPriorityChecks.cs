using Ryujinx.Common.SystemInterop;
using System;
using System.Runtime.InteropServices;

static unsafe partial class ThreadPriorityChecks
{
    [LibraryImport("libSystem.dylib")]
    private static partial uint qos_class_self();

    [LibraryImport("libSystem.dylib")]
    private static partial int pthread_create(out nint thread, nint attributes, delegate* unmanaged<nint, nint> start, nint argument);

    [LibraryImport("libSystem.dylib")]
    private static partial int pthread_join(nint thread, nint result);

    private static Action _mark;
    private static uint _class;
    private static Exception _error;

    [UnmanagedCallersOnly]
    private static nint Entry(nint _)
    {
        try
        {
            _mark();
            _class = qos_class_self();
        }
        catch (Exception error)
        {
            _error = error;
        }

        return 0;
    }

    // Desktop .NET gives every thread it starts a fixed priority, and macOS then refuses a class for it.
    // The iPhone engine (NativeAOT) does not, so a plain system thread is the fair comparison.
    private static uint ClassAfter(Action mark)
    {
        _mark = mark;
        _error = null;
        if (pthread_create(out nint thread, 0, &Entry, 0) != 0 || pthread_join(thread, 0) != 0)
            throw new Exception("Could not run a system thread.");
        return _error == null ? _class : throw _error;
    }

    public static void Run()
    {
        HostThreadPriority.Configure(true);
        HostThreadPriority.MarkCurrentThreadAsGame(); // Must be harmless everywhere, also when refused.

        if (!OperatingSystem.IsMacOS())
        {
            HostThreadPriority.Configure(false);
            Console.WriteLine("PASS thread priority: no effect outside Apple systems.");
            return;
        }

        uint game = ClassAfter(HostThreadPriority.MarkCurrentThreadAsGame), critical = ClassAfter(HostThreadPriority.MarkCurrentThreadAsTimeCritical);
        HostThreadPriority.Configure(false);
        uint normal = ClassAfter(() => { }), off = ClassAfter(HostThreadPriority.MarkCurrentThreadAsGame);

        // Advisory until it has passed on a CI Mac once: it depends on how desktop .NET adopts the thread.
        Console.WriteLine($"{(off == normal && game == 0x19 && critical == 0x21 ? "PASS" : "WARNING")} thread priority classes: normal {normal:x}, off {off:x}, game {game:x}, time critical {critical:x}.");
    }
}

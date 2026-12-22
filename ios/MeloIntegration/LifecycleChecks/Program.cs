// Boots the real engine services several times in one process, the way the iPhone app does when one game is
// closed and another is started, and drives them from a thread that belongs to no guest process, like the
// app's Swift side. It needs no game, keys or firmware.
using Ryujinx.Audio.Backends.Dummy;
using Ryujinx.Common.Configuration;
using Ryujinx.Common.Configuration.Hid;
using Ryujinx.Common.Configuration.Multiplayer;
using Ryujinx.Common.Configuration.Hid.Controller;
using Ryujinx.Common.Logging;
using Ryujinx.Cpu;
using Ryujinx.Graphics.GAL;
using Ryujinx.HLE;
using Ryujinx.HLE.HOS;
using Ryujinx.Horizon.Common;
using Ryujinx.Horizon.Kernel.Memory;
using Ryujinx.Horizon.Kernel.Process;
using Ryujinx.Horizon.Kernel.SupervisorCall;
using Ryujinx.Horizon.Kernel.Threading;
using Ryujinx.Horizon.Results;
using Ryujinx.Horizon.Sdk;
using Ryujinx.Horizon.Sdk.Account.Impl;
using Ryujinx.Horizon.Sdk.Am;
using Ryujinx.Horizon.Sdk.Fssrv.Impl;
using Ryujinx.Horizon.Sdk.Hid.Types;
using Ryujinx.Horizon.Sdk.Hid.Types.HidDevices;
using Ryujinx.Horizon.Sdk.Hid.Types.Npad;
using Ryujinx.Horizon.Sdk.HosBinder.Types;
using Ryujinx.Horizon.Sdk.Settings.Types;
using Ryujinx.Horizon.Sdk.Sf;
using Ryujinx.Horizon.Sdk.Sf.Cmif;
using Ryujinx.Horizon.Sdk.Sf.Hipc;
using Ryujinx.Horizon.Sdk.Sm;
using Ryujinx.Horizon.Sdk.Sm.Types;
using Ryujinx.Horizon.Services;
using Ryujinx.Horizon.Services.Account;
using Ryujinx.Horizon.Services.AppletManager;
using Ryujinx.Horizon.Services.Hid;
using Ryujinx.Horizon.Services.Ncm;
using Ryujinx.Horizon.Services.NvnFlinger;
using Ryujinx.Memory;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Threading;
using Switch = Ryujinx.HLE.Switch;

string data = Path.Combine(Path.GetTempPath(), "ryu-lifecycle-" + Environment.ProcessId);
Directory.CreateDirectory(data);
AppDomain.CurrentDomain.UnhandledException += (_, e) => { Console.WriteLine("FAIL unhandled: " + e.ExceptionObject); Console.Out.Flush(); };
if (!args.Contains("-v")) foreach (LogLevel level in new[] { LogLevel.Trace, LogLevel.Info, LogLevel.Stub }) Logger.SetEnable(level, false);

// Same order as Library.Initialize.
AppDataManager.Initialize(data);
VirtualFileSystem files = VirtualFileSystem.CreateInstance(new ModLoader());
LibHacHorizonManager.Initialize(files);
// Firmware the keys cannot open must not stop the app from opening.
string damaged = Path.Combine(data, "bis", "system", "Contents", "registered", "0123456789abcdef0123456789abcdef.nca");
Directory.CreateDirectory(damaged);
File.WriteAllBytes(Path.Combine(damaged, "00"), new byte[0x4000]);
NcmService.InitContentManager(files);
AccountService.AccountManager = new AccountManager(LibHacHorizonManager.RyujinxClient);
AmService.UserChannelPersistence = new UserChannelPersistence();

// Where the console puts each argument of the commands that carry several structures.
const string Ldn = "Ryujinx.Horizon.Services.Ldn.Ldn.Ipc.UserLocalCommunicationService", Bsd = "Ryujinx.Horizon.Services.Sockets.Bsd.Ipc.Client";
ExpectLayout(Ldn, 202, 0x00, 0x44, 0x78);
ExpectLayout(Ldn, 203, 0x00, 0x44, 0x64, 0x98);
ExpectLayout(Ldn, 302, 0x00, 0x44, 0x74, 0x78);
ExpectLayout(Ldn, 303, 0x00, 0x44, 0x64, 0x94, 0x98, 0xA0);
ExpectLayout(Bsd, 29, 0x00, 0x04, 0x08, 0x0C, 0x10);

// A start that fails half-way must leave nothing behind that stops the next one.
for (int i = 0; i < 3; i++)
{
    bool failed = false;
    try { Start((MemoryConfiguration)0xEE); } catch (Exception) { failed = true; }
    Expect(failed && Device.Current == null, "failed start unwound");
}

int baseline = 0;
const int Settled = 4, Rapid = 30;
for (int session = 1; session <= Settled + Rapid; session++)
{
    var clock = Stopwatch.StartNew();
    Switch device = null;
    Bounded("start", 30, () => device = Start(MemoryConfiguration.MemoryConfiguration4GiB));
    Bounded("services", 30, ServiceTable.WaitServicesReady);
    long started = clock.ElapsedMilliseconds;
    int threads = Process.GetCurrentProcess().Threads.Count;
    long memory = Process.GetCurrentProcess().PrivateMemorySize64 >> 20;

    Bounded("controller and dock changes from an app thread", 20, () =>
    {
        NpadDevices pads = HidService.HidImpl.Npads;
        pads.SupportedStyleTag = NpadStyleTag.FullKey | NpadStyleTag.JoyDual | NpadStyleTag.Handheld;
        pads.SetSupportedPlayer(Ryujinx.Horizon.Sdk.Hid.Types.Npad.PlayerIndex.Player1);
        for (int i = 0; i < 20; i++)
        {
            HidService.HidImpl.RefreshInputConfig([new StandardControllerInputConfig { PlayerIndex = Ryujinx.Common.Configuration.Hid.PlayerIndex.Player1, ControllerType = ControllerType.ProController }]);
            pads.Update([]);
            Expect(pads.ActiveCount == 1, "controller connected");
            HidService.HidImpl.RefreshInputConfig([]);
            pads.Update([]);
            Expect(pads.ActiveCount == 0, "controller disconnected");
            device.ChangeDockedModeState(i % 2 != 0);
        }
        device.TogglePauseEmulation(true);
        device.TogglePauseEmulation(false);
    });

    // Two stand-ins for a game that is closed while the engine is waiting on its behalf: for a free frame
    // buffer, and for network data that never comes.
    using var frameWait = new ManualResetEventSlim();
    using var networkWait = new ManualResetEventSlim();
    StartGame(device, sm =>
    {
        ulong pid = Ryujinx.Horizon.Horizon.GetCurrentProcess().Pid;
        var producer = (BufferQueueProducer)NvnFlingerService.SurfaceFlinger.CreateLayer(out _, pid);
        int binder = HOSBinderManager.RegisterBinderObject(new FullQueue(producer.Core, frameWait));
        sm.GetServiceHandle(out int display, ServiceName.Encode("dispdrv")).AbortOnFailure();
        Send(display, 1, [binder, 0, 0]);
    });
    StartGame(device, sm =>
    {
        sm.GetServiceHandle(out int sockets, ServiceName.Encode("bsd:u")).AbortOnFailure();
        Send(sockets, 0, new int[16], sendPid: true, copyHandle: KHandleTable.SelfProcessHandle);
        Send(sockets, 31, new int[4]);
        ulong memory = new Ryujinx.Horizon.Common.HeapAllocator().Allocate(0x1000, 0x1000);
        KProcess self = Ryujinx.Horizon.Horizon.GetCurrentProcess();
        self.CpuMemory.Write(memory, 1L << 32); // Descriptor 0, waiting for input.
        networkWait.Set();
        Result polled = ServiceUtil.SendRequest(out _, sockets, 6, false, System.Runtime.InteropServices.MemoryMarshal.AsBytes<int>([1, -1]),
            [HipcBufferFlags.In | HipcBufferFlags.AutoSelect, HipcBufferFlags.Out | HipcBufferFlags.AutoSelect],
            [new PointerAndSize(memory, 8), new PointerAndSize(memory + 0x100, 8)]);
        Expect(polled != Result.Success, "network wait held until the stop");
    });
    // And three that never stop asking, so that the close lands in the middle of a request.
    for (int i = 0; i < 3; i++) StartGame(device, sm =>
    {
        sm.GetServiceHandle(out int sockets, ServiceName.Encode("bsd:u")).AbortOnFailure();
        while (Send(sockets, 1, new int[4], sendPid: true) == Result.Success) { }
    });
    Expect(frameWait.Wait(10000) && networkWait.Wait(10000), "stand-in games reached their waits");
    Thread.Sleep(100);

    // Same order as CleanupSession. Every second session stops while paused, as the in-game menu does.
    clock.Restart();
    if (session % 2 == 0) device.TogglePauseEmulation(true);
    Bounded("processes", 20, device.Processes.ClearAllProcesses);
    Bounded("kernel", 20, device.System.Dispose);
    Bounded("GPU", 20, device.DisposeGpu);
    Bounded("memory", 20, device.Dispose);
    long stopped = clock.ElapsedMilliseconds;
    Expect(Device.Current == null && HidService.HidImpl == null, "session state cleared as soon as the stop returns");
    device = null;
    if (session > Settled && session < Settled + Rapid) continue; // Straight into the next game.
    Thread.Sleep(1500);
    GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect();
    int left = Process.GetCurrentProcess().Threads.Count;
    if (session == 1) baseline = left;
    Console.WriteLine($"session {session}: start {started} ms, {threads} threads, {memory} MB private; stop {stopped} ms, {left} threads and {Process.GetCurrentProcess().PrivateMemorySize64 >> 20} MB left");
    Expect(left <= baseline + 6, "no threads kept from closed sessions");
}
Console.WriteLine($"PASS engine lifecycle: 3 failed starts unwound; {Settled} settled and {Rapid} back-to-back sessions in one process; controllers, dock and pause driven from an app thread; each closed during a frame wait, a network wait and a stream of requests.");
try { Directory.Delete(data, true); } catch (IOException) { }
Environment.Exit(0);

Switch Start(MemoryConfiguration memory) => new(
    new DeviceConfig(memory, MemoryManagerMode.SoftwarePageTable, false, false, 0,
        false, LibHac.Tools.FsSystem.IntegrityCheckLevel.None, false, MultiplayerMode.LdnMitm, "", "UTC", 0,
        Language.AmericanEnglish, RegionCode.USA, true, 0, new DirtyHacks(Array.Empty<ulong>())),
    new HorizonConfig(false, false, "0", "", false, AspectRatio.Fixed16x9, VSyncMode.Switch, 0, TickSource.RealityTickScalar, 1f),
    files, new NoRenderer(), null, new DummyHardwareDeviceDriver());

static void StartGame(Switch device, Action<SmApi> body)
{
    uint[] capabilities = [(uint)(((KScheduler.CpuCoresCount - 1) << 24) + ((KScheduler.CpuCoresCount - 1) << 16) + 0x63F7), 0x1FFFFFCF, 0x207FFFEF, 0x47E0060F, 0x0048BFFF, 0x01007FFF];
    var info = new ProcessCreationInfo("game", 1, 0x0100000000010000, 0x8000000, 1,
        ProcessCreationFlags.EnableAslr | ProcessCreationFlags.AddressSpace64Bit | ProcessCreationFlags.Is64Bit | ProcessCreationFlags.IsApplication, 0, 0);
    var game = new KProcess();
    game.Initialize(info, capabilities, device.System.ResourceLimit, MemoryRegion.Application, null, () =>
    {
        var sm = new SmApi();
        sm.Initialize().AbortOnFailure();
        body(sm);
    }).AbortOnFailure();
    device.System.Processes.TryAdd(game.Pid, game);
    game.Start(44, 0x1000).AbortOnFailure();
}

// One request to a service, as a game sends it.
static Result Send(int session, uint command, int[] arguments, bool sendPid = false, int copyHandle = 0)
{
    ulong tls = Ryujinx.Horizon.Horizon.CurrentThread.ThreadContext.TlsAddress;
    using (WritableRegion region = Ryujinx.Horizon.Horizon.GetCurrentProcess().CpuMemory.GetWritableRegion(tls, 0x100))
    {
        CmifRequest request = CmifMessage.CreateRequest(region.Memory.Span, new CmifRequestFormat { DataSize = arguments.Length * 4, RequestId = command, SendPid = sendPid, HandlesCount = copyHandle != 0 ? 1 : 0 });
        if (copyHandle != 0) request.Hipc.CopyHandles[0] = copyHandle;
        System.Runtime.InteropServices.MemoryMarshal.AsBytes<int>(arguments).CopyTo(request.Data);
    }
    return Syscall.SendSyncRequest(session);
}

static void ExpectLayout(string type, int command, params int[] offsets)
{
    const BindingFlags Hidden = BindingFlags.Instance | BindingFlags.NonPublic;
    var service = (IServiceObject)RuntimeHelpers.GetUninitializedObject(typeof(ServiceTable).Assembly.GetType(type, true));
    object processor = typeof(CommandHandler).GetField("_processor", Hidden).GetValue(service.GetCommandHandlers().Item1[command]);
    var arguments = (CommandArg[])processor.GetType().GetField("_args", Hidden).GetValue(processor);
    int[] found = RawDataOffsetCalculator.CalculateCmif(arguments.Where(x => x.Type == CommandArgType.InArgument).ToArray())[..^1];
    Expect(found.SequenceEqual(offsets), $"{type} command {command} arguments at {string.Join(' ', found.Select(x => x.ToString("X")))}");
}

static void Expect(bool ok, string what)
{
    if (ok) return;
    Console.WriteLine("FAIL " + what);
    Environment.Exit(1);
}

static void Bounded(string what, int seconds, Action action)
{
    Exception error = null;
    var thread = new Thread(() => { try { action(); } catch (Exception e) { error = e; } }) { IsBackground = true, Name = "App thread" };
    thread.Start();
    Expect(thread.Join(TimeSpan.FromSeconds(seconds)), what + " did not finish");
    if (error != null) Expect(false, what + ": " + error);
}

// A frame queue with nothing free, reached through the real display service thread.
sealed class FullQueue(BufferQueueCore core, ManualResetEventSlim waiting) : IBinder
{
    public string InterfaceToken => "";
    public Ryujinx.Audio.ResultCode AdjustRefcount(int addVal, int type)
    {
        lock (core.Lock)
        {
            waiting.Set();
            while (core.Active) core.WaitDequeueEvent();
        }
        return default;
    }
    public void GetNativeHandle(uint typeId, out KReadableEvent readableEvent) => readableEvent = null;
    public void OnTransact(uint code, uint flags, Parcel inputParcel, Parcel outputParcel) { }
}

sealed class NoRenderer : IRenderer
{
    public event EventHandler<ScreenCaptureImageInfo> ScreenCaptured { add { } remove { } }
    public bool PreferThreading => false;
    public IPipeline Pipeline => null;
    public IWindow Window => null;
    public uint ProgramCount => 0;
    public void BackgroundContextAction(Action action, bool alwaysBackground = false) => action();
    public BufferHandle CreateBuffer(int size, BufferAccess access = BufferAccess.Default) => throw new NotSupportedException();
    public BufferHandle CreateBuffer(nint pointer, int size) => throw new NotSupportedException();
    public BufferHandle CreateBufferSparse(ReadOnlySpan<BufferRange> storageBuffers) => throw new NotSupportedException();
    public IImageArray CreateImageArray(int size, bool isBuffer) => throw new NotSupportedException();
    public IProgram CreateProgram(ShaderSource[] shaders, ShaderInfo info) => throw new NotSupportedException();
    public ISampler CreateSampler(SamplerCreateInfo info) => throw new NotSupportedException();
    public ITexture CreateTexture(TextureCreateInfo info) => throw new NotSupportedException();
    public ITextureArray CreateTextureArray(int size, bool isBuffer) => throw new NotSupportedException();
    public bool PrepareHostMapping(nint address, ulong size) => false;
    public void CreateSync(ulong id, bool strict) { }
    public void DeleteBuffer(BufferHandle buffer) { }
    public PinnedSpan<byte> GetBufferData(BufferHandle buffer, int offset, int size) => throw new NotSupportedException();
    public Capabilities GetCapabilities() => default;
    public ulong GetCurrentSync() => 0;
    public HardwareInfo GetHardwareInfo() => default;
    public IProgram LoadProgramBinary(byte[] programBinary, bool hasFragmentShader, ShaderInfo info) => throw new NotSupportedException();
    public void SetBufferData(BufferHandle buffer, int offset, ReadOnlySpan<byte> data) { }
    public void UpdateCounters() { }
    public void PreFrame() { }
    public ICounterEvent ReportCounter(CounterType type, EventHandler<ulong> resultHandler, float divisor, bool hostReserved) => null;
    public void ResetCounter(CounterType type) { }
    public void WaitSync(ulong id) { }
    public void Initialize(GraphicsDebugLevel logLevel) { }
    public void SetInterruptAction(Action<Action> interruptAction) { }
    public void Screenshot() { }
    public void Dispose() { }
}

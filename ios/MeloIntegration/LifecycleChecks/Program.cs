// Boots the real engine services several times in one process, the way the iPhone app does when one game is
// closed and another is started, and drives them from a thread that belongs to no guest process, like the
// app's Swift side. It needs no game, keys or firmware.
using Ryujinx.Audio.Backends.Dummy;
using Ryujinx.Common.Configuration;
using Ryujinx.Common.Configuration.Hid;
using Ryujinx.Common.Configuration.Multiplayer;
using Ryujinx.Common.Configuration.Hid.Controller;
using Ryujinx.Common.Logging;
using Ryujinx.Common.Logging.Targets;
using Ryujinx.Cpu;
using Ryujinx.Graphics.GAL;
using Ryujinx.HLE;
using Ryujinx.HLE.HOS;
using Ryujinx.Horizon.Common;
using Ryujinx.Horizon.Kernel.Memory;
using Ryujinx.Horizon.Sdk.Account.Impl;
using Ryujinx.Horizon.Sdk.Am;
using Ryujinx.Horizon.Sdk.Fssrv.Impl;
using Ryujinx.Horizon.Sdk.Hid.Types;
using Ryujinx.Horizon.Sdk.Hid.Types.HidDevices;
using Ryujinx.Horizon.Sdk.Hid.Types.Npad;
using Ryujinx.Horizon.Sdk.Settings.Types;
using Ryujinx.Horizon.Services;
using Ryujinx.Horizon.Services.Account;
using Ryujinx.Horizon.Services.AppletManager;
using Ryujinx.Horizon.Services.Hid;
using Ryujinx.Horizon.Services.Ncm;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using Switch = Ryujinx.HLE.Switch;

string data = Path.Combine(Path.GetTempPath(), "ryu-lifecycle-" + Environment.ProcessId);
Directory.CreateDirectory(data);
AppDomain.CurrentDomain.UnhandledException += (_, e) => { Console.WriteLine("FAIL unhandled: " + e.ExceptionObject); Console.Out.Flush(); };
if (args.Contains("-v")) Logger.AddTarget(new ConsoleLogTarget("console"));

// Same order as Library.Initialize.
AppDataManager.Initialize(data);
VirtualFileSystem files = VirtualFileSystem.CreateInstance(new ModLoader());
LibHacHorizonManager.Initialize(files);
NcmService.InitContentManager(files);
AccountService.AccountManager = new AccountManager(LibHacHorizonManager.RyujinxClient);
AmService.UserChannelPersistence = new UserChannelPersistence();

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
Console.WriteLine($"PASS engine lifecycle: 3 failed starts unwound; {Settled} settled and {Rapid} back-to-back sessions in one process; controllers, dock and pause driven from an app thread.");
try { Directory.Delete(data, true); } catch (IOException) { }
Environment.Exit(0);

Switch Start(MemoryConfiguration memory) => new(
    new DeviceConfig(memory, MemoryManagerMode.SoftwarePageTable, false, false, 0,
        false, LibHac.Tools.FsSystem.IntegrityCheckLevel.None, false, MultiplayerMode.LdnMitm, "", "UTC", 0,
        Language.AmericanEnglish, RegionCode.USA, true, 0, new DirtyHacks(Array.Empty<ulong>())),
    new HorizonConfig(false, false, "0", "", false, AspectRatio.Fixed16x9, VSyncMode.Switch, 0, TickSource.RealityTickScalar, 1f),
    files, new NoRenderer(), null, new DummyHardwareDeviceDriver());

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

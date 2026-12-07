using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using Ryujinx.Common.Configuration.Hid;
using Ryujinx.Common.Configuration.Hid.Controller;
using Ryujinx.Input;
using Ryujinx.Input.HLE;

static class InputRoutingChecks
{
    sealed class FakeDriver : IGamepadDriver
    {
        public string[] Ids = [];
        public string DriverName => "Check";
        public ReadOnlySpan<string> GamepadsIds => Ids;
        public event Action<string> OnGamepadConnected { add { } remove { } }
        public event Action<string> OnGamepadDisconnected { add { } remove { } }
        public IGamepad GetGamepad(string id) => null;
        public IEnumerable<IGamepad> GetGamepads() => [];
        public void Dispose() { }
    }

    public static void Run()
    {
        var keyboard = new FakeDriver();
        using var manager = new NpadManager(keyboard, new FakeDriver(), new FakeDriver());
        const BindingFlags flags = BindingFlags.Instance | BindingFlags.NonPublic;
        var get = typeof(NpadManager).GetMethod("GetPlayerInputAssignment", flags)!;
        PlayerInputAssignment Route(InputConfig config) => (PlayerInputAssignment)get.Invoke(manager, [config])!;

        var single = new StandardControllerInputConfig
        {
            Id = "0-pad", Backend = InputBackendType.GamepadSDL3,
            PlayerIndex = PlayerIndex.Player1, ControllerType = ControllerType.ProController,
        };
        PlayerInputAssignment first = Route(single);
        if (!ReferenceEquals(first, Route(single)))
            throw new Exception("Input polling rebuilt an unchanged player's routing.");
        if (first.EnableDynamicInputSwap || first.Devices.Count != 1 || first.Devices[0].Id != "0-pad")
            throw new Exception("Cached routing differs from the original synthesised assignment.");

        var swap = new StandardControllerInputConfig
        {
            Id = "1-pad", Backend = InputBackendType.GamepadSDL3, EnableDynamicGamepadSwap = true,
            PlayerIndex = PlayerIndex.Player2, ControllerType = ControllerType.ProController,
        };
        PlayerInputAssignment noKeyboard = Route(swap);
        if (noKeyboard.Devices.Any(d => d.Type == AssignedInputDeviceType.Keyboard))
            throw new Exception("Routing invented a keyboard device.");
        keyboard.Ids = ["0"];
        PlayerInputAssignment withKeyboard = Route(swap);
        if (ReferenceEquals(noKeyboard, withKeyboard) ||
            !withKeyboard.Devices.Any(d => d.Type == AssignedInputDeviceType.Keyboard && d.Id == "0"))
            throw new Exception("A newly connected keyboard was not added to dynamic input swap routing.");

        manager.ReloadConfiguration(new List<InputConfig> { single }, false, false);
        if (ReferenceEquals(first, Route(single)))
            throw new Exception("Reloading the controller configuration reused stale routing.");

        Console.WriteLine("PASS input routing is reused between polls and rebuilt after configuration or keyboard changes.");
    }
}

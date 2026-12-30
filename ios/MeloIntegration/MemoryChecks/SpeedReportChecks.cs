using Ryujinx.Common;
using Ryujinx.Common.Configuration;
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Text.Json;

// Plays made-up sessions with a known cause for every slow frame.
static class SpeedReportChecks
{
    private const string Title = "0100ABCDEF000001";
    private const double Sixty = 1.0 / 60;

    private static string _file;

    public static void Run()
    {
        string folder = Path.Combine(AppDataManager.GamesDirPath, Title.ToLowerInvariant());
        _file = Path.Combine(folder, "speed-report.json");
        Directory.CreateDirectory(folder);

        try
        {
            Check();
        }
        finally
        {
            Directory.Delete(folder, true);
        }
    }

    private static void Check()
    {
        JsonElement steady = Session(() => Frames(3000, Sixty));
        Expect(Lost(steady).All(ms => ms == 0) && Number(steady, "averageFps") == 60 && Number(steady, "targetFps") == 60, "steady 60");

        foreach (int asked in new[] { 30, 0 })
        {
            JsonElement half = Session(() => Frames(1500, 1.0 / 30), asked);
            Expect(Lost(half).All(ms => ms == 0) && Number(half, "averageFps") == 30 && Number(half, "targetFps") == 30, "steady 30");
        }

        // A game that asks for 60 and gets a steady 30, for the whole session or after getting hot.
        JsonElement slow = Session(() => Frames(1500, 1.0 / 30));
        Expect(Number(slow, "targetFps") == 60 && Math.Abs(Cause(slow, "lostMs", "processor") - 25_000) < 5, "slow throughout");
        JsonElement tired = Session(() => { Frames(1200, Sixty); Frames(1800, 1.0 / 30); });
        Expect(Number(tired, "targetFps") == 60 && Math.Abs(Lost(tired).Sum() - 30_000) < 5, "slow after a while");

        // A menu at 60 before a game at 30, changing over in the middle of a window.
        JsonElement menu = Session(() => { Frames(700, Sixty); SpeedReport.SetTarget(30); Frames(3000, 1.0 / 30); });
        Expect(Lost(menu).All(ms => ms == 0) && Number(menu, "averageFps") == 30 && Number(menu, "targetFps") == 30, "menu at another speed");

        // Every frame waits 8 ms to be shown. That is not why some are late, unless they would be on time without it.
        JsonElement shown = Session(() => { for (int i = 0; i < 1500; i++) { Frames(1, Sixty, SpeedReport.Wait.Presenting, 8); Frames(1, 2 * Sixty, SpeedReport.Wait.Presenting, 8); } });
        Expect(Cause(shown, "lostMs", "processor") == Lost(shown).Sum() && Number(shown, "presentWaitMsPerFrame") >= 8, "routine wait");
        foreach (int wait in new[] { 18, 11 })
        {
            JsonElement full = Session(() => Frames(1500, 0.025, SpeedReport.Wait.Presenting, wait));
            Expect(Cause(full, "lostMs", "graphics") == Lost(full).Sum() && Lost(full).Sum() > 0, "graphics chip too slow");
        }

        // Late frames that the next ones make up for.
        JsonElement uneven = Session(() => { for (int i = 0; i < 1500; i++) { Frames(1, 1.5 * Sixty); Frames(1, 0.5 * Sixty); } });
        Expect(Lost(uneven).Sum() < 5 && Number(uneven, "averageFps") == 60, "uneven but not slow");

        // Every other frame misses its slot: 40 FPS on average.
        JsonElement dips = Session(() => { for (int i = 0; i < 1500; i++) { Frames(1, Sixty); Frames(1, 2 * Sixty, SpeedReport.Wait.Graphics, 12); } });
        Expect(Number(dips, "averageFps") == 40 && Number(dips, "targetFps") == 60, "40 FPS");
        Expect(Cause(dips, "lostMs", "graphics") == Lost(dips).Sum() && Math.Abs(Lost(dips).Sum() - 1500 * 1000 * Sixty) < 5, "dips blamed on the graphics chip");

        JsonElement busy = Session(() => Frames(1600, 0.025, SpeedReport.Wait.Graphics, 1));
        Expect(Number(busy, "targetFps") == 60 && Cause(busy, "lostMs", "processor") == Lost(busy).Sum() && Lost(busy).Sum() > 0, "a short wait is not the cause");

        JsonElement mixed = Session(() =>
        {
            Frames(1500, Sixty);
            Frames(1, 0.3, SpeedReport.Wait.Shaders, 250);
            Frames(1, 1.5, SpeedReport.Wait.Shaders, 1400);
            Frames(1, 0.2, SpeedReport.Wait.Code, 150);
            Frames(1, 5); // Loading screen.
            SpeedReport.SkipNextFrame();
            Frames(1, 100, SpeedReport.Wait.Shaders, 90_000); // Paused.
            SpeedReport.SetHeat(2);
            Frames(1500, Sixty);
            SpeedReport.SetHeat(0);
        });
        Expect(Cause(mixed, "hitches", "shaders") == 2 && Cause(mixed, "hitches", "code") == 1 && Cause(mixed, "hitches", "processor") == 0, "hitches");
        Expect(Number(mixed, "averageFps") < 60 && Number(mixed, "worstFrameMs") == 1500 && Math.Abs(Number(mixed, "playedSeconds") - 52) <= 1, "pauses and loading screens do not count");
        Expect(Number(mixed, "hottest") == 2 && Number(mixed, "codeTranslations") == 1, "heat and translations");

        // The app reads a sample with the same fields.
        using JsonDocument sample = JsonDocument.Parse(File.ReadAllText(Path.Combine(Folder(), "..", "speed-report-sample.json")));
        Expect(Fields(mixed).SequenceEqual(Fields(sample.RootElement)), "same fields as speed-report-sample.json");

        // Saving part-way keeps counting, and a very short session leaves the last report alone.
        GameSession.Begin(Title);
        Frames(2400, Sixty);
        GameSession.Save();
        Expect(Number(Read(), "playedSeconds") == 40, "saved when paused");
        Frames(2400, Sixty);
        GameSession.End();
        Expect(Number(Read(), "playedSeconds") == 80, "saved at the end");
        GameSession.Begin(Title);
        Frames(600, Sixty);
        GameSession.End();
        Expect(Number(Read(), "playedSeconds") == 80, "short session");

        // Switched off: nothing is timed or written, and it works again once switched on.
        SpeedReport.Enabled = false;
        GameSession.Begin(Title);
        Expect(SpeedReport.Start() == 0, "off times nothing");
        Frames(2400, Sixty);
        GameSession.Save();
        SpeedReport.Enabled = true;
        Expect(SpeedReport.Start() == 0, "on again only with the next game");
        GameSession.End();
        Expect(Number(Read(), "playedSeconds") == 80, "off writes nothing");
        Expect(Number(Session(() => Frames(2400, Sixty)), "playedSeconds") == 40, "on again");

        GameSession.Begin(null);
        Expect(GameSession.DataPath == null, "homebrew has no folder");
        Frames(2400, Sixty);
        GameSession.End();
        Expect(SpeedReport.Start() == 0, "nothing is timed between games");

        Console.WriteLine("PASS speed report: steady 60 and 30, sustained slowness, menus, routine waits, uneven frames, dips, hitches, loading, pauses, heat, saving part-way, short sessions and the switch.");
    }

    private static JsonElement Session(Action play, int asked = 60)
    {
        File.Delete(_file);
        SpeedReport.SetTarget(asked);
        GameSession.Begin(Title);
        Frames(1, 60); // The time before the first frame.
        play();
        GameSession.End();
        return Read();
    }

    private static void Frames(int count, double seconds, SpeedReport.Wait wait = default, double waitMs = 0)
    {
        for (int i = 0; i < count; i++)
        {
            if (waitMs > 0) SpeedReport.Stop(wait, Stopwatch.GetTimestamp() - (long)(waitMs / 1000 * Stopwatch.Frequency));
            SpeedReport.RecordFrame(seconds);
        }
    }

    private static JsonElement Read() => JsonDocument.Parse(File.ReadAllText(_file)).RootElement;
    private static double Number(JsonElement report, string name) => report.GetProperty(name).GetDouble();
    private static double Cause(JsonElement report, string table, string name) => report.GetProperty(table).GetProperty(name).GetDouble();
    private static double[] Lost(JsonElement report) => report.GetProperty("lostMs").EnumerateObject().Select(cause => cause.Value.GetDouble()).ToArray();

    private static string[] Fields(JsonElement report) => report.EnumerateObject().SelectMany(field => field.Value.ValueKind == JsonValueKind.Object
        ? field.Value.EnumerateObject().Select(inner => field.Name + "." + inner.Name)
        : [field.Name]).ToArray();

    private static string Folder([CallerFilePath] string path = null) => Path.GetDirectoryName(path);

    private static void Expect(bool condition, string what)
    {
        if (!condition) throw new Exception($"Speed report: {what}. {(File.Exists(_file) ? File.ReadAllText(_file) : "No file.")}");
    }
}

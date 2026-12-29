using Ryujinx.Common.Configuration;
using Ryujinx.HLE.HOS;
using System;
using System.IO;
using System.Linq;

static class ModSwitchChecks
{
    // The app writes mods.json (overlay ModSwitches.swift). This is the engine's side of that agreement.
    public static void Run()
    {
        string root = Path.Combine(Path.GetTempPath(), "mod-checks-" + Guid.NewGuid());
        try
        {
            // Without an existing folder the engine falls back to the user's real Ryujinx folder.
            Directory.CreateDirectory(root);
            AppDataManager.Initialize(root);
            if (AppDataManager.BaseDirPath != Path.GetFullPath(root)) throw new Exception("The mod test is not in its own folder.");
            const ulong Title = 0x0100ABCDEF000000;
            DirectoryInfo contents = new(Path.Combine(AppDataManager.GetModsPath(), "contents"));
            string mods = Path.Combine(contents.FullName, "0100abcdef000000");
            foreach (string folder in new[] { "Off/romfs", "Off/exefs", "Off/cheats", "Deep/v2/romfs", "On/romfs", "romfs", "exefs", "cheats" })
                Directory.CreateDirectory(Path.Combine(mods, folder));
            const string Cheat = "[Test]\n04000000 00000000 00000000\n";
            File.WriteAllText(Path.Combine(mods, "Off/cheats/0123456789ABCDEF.txt"), Cheat);
            File.WriteAllText(Path.Combine(mods, "cheats/FEDCBA9876543210.txt"), Cheat);
            File.WriteAllText(Path.Combine(mods, "romfs.bin"), "");
            File.WriteAllText(Path.Combine(mods, "exefs.nsp"), "");

            string[] Enabled(params string[] switchedOff)
            {
                string games = Path.Combine(AppDataManager.GamesDirPath, "0100abcdef000000");
                Directory.CreateDirectory(games);
                // Swift's JSONEncoder: sorted lower-case keys, escaped slashes.
                string entries = string.Join(", ", switchedOff.Select(path =>
                    $"{{ \"enabled\" : false, \"name\" : \"x\", \"path\" : \"{(path.EndsWith('/') ? Path.GetFullPath(Path.Combine(mods, path[..^1])) + "/" : Path.GetFullPath(Path.Combine(mods, path))).Replace("\\", "\\\\").Replace("/", "\\/")}\" }}"));
                File.WriteAllText(Path.Combine(games, "mods.json"), $"{{ \"mods\" : [ {entries} ] }}");

                ModLoader.ModCache cache = new();
                ModLoader.QueryContentsDir(cache, contents, Title, []);
                return cache.RomfsDirs.Concat(cache.ExefsDirs).Where(mod => mod.Enabled)
                    .Select(mod => Path.GetRelativePath(mods, mod.Path.FullName).Replace('\\', '/'))
                    .Concat(cache.RomfsContainers.Where(mod => mod.Enabled).Select(mod => mod.Path.Name))
                    // The engine applies every listed ExeFS file, also one marked as off.
                    .Concat(cache.ExefsContainers.Select(mod => mod.Path.Name))
                    .Concat(cache.Cheats.Select(cheat => cheat.Path.Directory.Parent.Name == "Off" ? "Off/cheats" : "cheats")).Order().ToArray();
            }
            void Expect(string[] actual, params string[] expected)
            {
                if (!actual.SequenceEqual(expected.Order()))
                    throw new Exception($"Mod switches: expected [{string.Join(", ", expected)}], got [{string.Join(", ", actual)}].");
            }

            string[] all = ["Off/romfs", "Off/exefs", "Off/cheats", "Deep/v2/romfs", "On/romfs", "romfs", "exefs", "cheats", "romfs.bin", "exefs.nsp"];
            Expect(Enabled(), all);
            Expect(Enabled("Off"), all.Where(item => !item.StartsWith("Off/")).ToArray());
            Expect(Enabled("Deep", "Deep/v2"), all.Except(["Deep/v2/romfs"]).ToArray());
            foreach (string file in new[] { "romfs.bin", "exefs.nsp" })
                Expect(Enabled(file), all.Except([file]).ToArray());
            foreach (string bare in new[] { "romfs", "exefs", "cheats" })
                Expect(Enabled(bare + "/"), all.Except([bare]).ToArray());
            Console.WriteLine("PASS mod switches: the engine skips plain, nested, bare and single-file mods and cheats that are off, and loads the rest.");
        }
        finally
        {
            if (Directory.Exists(root)) Directory.Delete(root, true);
        }
    }
}

// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H2 and H9 without the network: the Mac tests' saved answer from GitHub's
// API (0.12.185's release as published, its sums file byte for byte),
// versions compared as numbers, QEMU's version line read, and QEMU found
// in a made-up folder tree with a made-up environment.

using Xunit;

namespace Kosmos.Launcher.Tests;

public class ReleasesTests
{
    static string Fixture(string name) => File.ReadAllText(QemuCommandTests.FixturePath(name));

    [Fact]
    public void ParsesTheRelease()
    {
        var r = Releases.Parse(Fixture("release-0.12.185.json"));
        Assert.Equal("v0.12.185", r.Tag);
        Assert.Equal(KosmosVersion.Of("0.12.185"), r.Version);
        Assert.Equal("kosmos-0.12.185-x86_64.bin", r.Kernel?.Name);
        Assert.Equal(49_009_944, r.Kernel?.Size);
        Assert.Equal("kosmos-0.12.185-home.img.gz", r.Home?.Name);
        Assert.Equal("sha256:0d83a1868aed2c4944252c58f60c0eb24f29be80b398f49ff91d276f9cf5c3a4", r.Sums?.Digest);
        Assert.Equal(49_009_944 + 359_280_516 + 271, r.NewMachineBytes);
        Assert.Equal(49_009_944 + 271, r.UpdateBytes);
        Assert.False(r.HasPackages);
        Assert.Equal(["Remote Terminal, an SSH client in a window.", "Preferences' System page.",
                      "Tracker draws before it lists a folder."], r.NoteItems);
        Assert.Equal(new DateTimeOffset(2026, 12, 1, 16, 31, 50, TimeSpan.Zero), r.Published);
    }

    [Fact]
    public void UnreadableAnswer()
    {
        Assert.Throws<ReleaseException>(() => Releases.Parse("""{"message":"Not Found"}"""));
        Assert.Throws<ReleaseException>(() => Releases.Parse("""{"tag_name":"latest","assets":[]}"""));
        Assert.Throws<ReleaseException>(() => Releases.Parse("""{"tag_name":"launcher-v0.1.0","assets":[]}"""));
        Assert.Throws<ReleaseException>(() => Releases.Parse("not json"));
    }

    [Fact]
    public void Sums()
    {
        var sums = new Sha256Sums(Fixture("SHA256SUMS"));
        Assert.Equal(3, sums.ByName.Count);
        Assert.Equal("79a19d321476b454b681cca7dc0b20ed2a3133d7f5625d5ec27eb91baedbc56c",
                     sums["kosmos-0.12.185-x86_64.bin"]);
        // The sums agree with GitHub's own digests in the same answer.
        var r = Releases.Parse(Fixture("release-0.12.185.json"));
        foreach (var a in r.Assets.Where(a => a.Name != "SHA256SUMS"))
            Assert.Equal(a.Digest, "sha256:" + sums[a.Name]);
        var a64 = new string('a', 64);
        Assert.Equal(new Dictionary<string, string> { ["bin.img"] = a64 },
                     new Sha256Sums($"nonsense\r\n{a64} *bin.img\r\n").ByName);
    }

    [Fact]
    public void VersionsCompareAsNumbers()
    {
        static KosmosVersion V(string s) => KosmosVersion.Of(s);
        Assert.True(V("0.9.9") < V("0.10.0"));
        Assert.True(V("v0.12.185") < V("0.12.205"));
        Assert.Equal(V("v1.2.3"), V("1.2.3"));
        Assert.Equal(V("1.2"), V("1.2.0"));
        Assert.Equal(V("1.2").GetHashCode(), V("1.2.0").GetHashCode());
        Assert.Null(KosmosVersion.Parse("1.x"));
        Assert.Null(KosmosVersion.Parse(""));
        Assert.Null(KosmosVersion.Parse("1..2"));
    }

    [Fact]
    public void QemuVersionLine()
    {
        Assert.Equal(KosmosVersion.Of("11.1.0"),
                     QemuLocator.ParseVersion("QEMU emulator version 11.1.0 (v11.1.0-11803-g0a7e3f1b2c)\r\nCopyright (c) 2003-2026"));
        Assert.Equal(KosmosVersion.Of("8.2.2"),
                     QemuLocator.ParseVersion("QEMU emulator version 8.2.2 (Debian 1:8.2.2+ds-0ubuntu1)"));
        Assert.Null(QemuLocator.ParseVersion("is not recognized as an internal or external command"));
        Assert.Null(QemuLocator.ParseVersion(null));
    }

    [Fact]
    public void KnownFoldersFromTheEnvironment()
    {
        var env = new Dictionary<string, string>
        {
            ["ProgramFiles"] = @"C:\Program Files",
            ["ProgramFiles(x86)"] = @"C:\Program Files (x86)",
            ["USERPROFILE"] = @"C:\Users\Diego",
            ["ProgramData"] = @"C:\ProgramData",
        };
        var folders = QemuLocator.KnownFolders(k => env.GetValueOrDefault(k));
        var sep = Path.DirectorySeparatorChar;
        string J(params string[] p) => string.Join(sep, p);
        Assert.Equal([J(@"C:\Program Files", "qemu"), J(@"C:\Program Files (x86)", "qemu"),
                      J(@"C:\Users\Diego", "scoop", "shims"), J(@"C:\Users\Diego", "scoop", "apps", "qemu", "current"),
                      J(@"C:\ProgramData", "chocolatey", "bin")], folders);
        Assert.Empty(QemuLocator.KnownFolders(_ => null));
    }

    [Fact]
    public void FindingQemu()
    {
        var root = Directory.CreateTempSubdirectory("kl-qemu-").FullName;
        try
        {
            string Dir(string n) => Directory.CreateDirectory(Path.Combine(root, n)).FullName;
            var programFiles = Dir("Program Files qemu");
            var scoop = Dir("scoop shims");
            var old = Dir("old");
            var empty = Dir("empty");
            var versions = new Dictionary<string, string>();
            void Tool(string dir, string line)
            {
                var p = Path.Combine(dir, QemuLocator.Program);
                File.WriteAllBytes(p, []);
                versions[p] = line;
            }
            QemuLocator L(IReadOnlyList<string> folders, string path) =>
                new(folders, path) { VersionOf = p => versions.GetValueOrDefault(p) };

            Assert.IsType<QemuSearch.Missing>(L([empty], "").Search());
            Assert.IsType<QemuSearch.Missing>(L([], $"{empty};;").Search());

            Tool(old, "QEMU emulator version 6.2.0");
            var tooOld = L([old], "").Search();
            Assert.Equal(KosmosVersion.Of("6.2.0"), Assert.IsType<QemuSearch.TooOld>(tooOld).Install.Version);

            // The installer's folder is found though PATH does not name it,
            // and comes before PATH.
            Tool(programFiles, "QEMU emulator version 11.1.0 (v11.1.0)");
            Tool(scoop, "QEMU emulator version 10.2.0");
            var found = Assert.IsType<QemuSearch.Found>(L([programFiles, scoop], old).Search());
            Assert.Equal(Path.Combine(programFiles, QemuLocator.Program), found.Install.Path);

            // Only on PATH, among folders with quotes and a trailing slash; one too
            // old before it does not hide it.
            found = Assert.IsType<QemuSearch.Found>(L([empty], $"\"{old}\";{scoop}{Path.DirectorySeparatorChar}").Search());
            Assert.Equal(KosmosVersion.Of("10.2.0"), found.Install.Version);

            // A program that answers nothing is passed over.
            versions[Path.Combine(programFiles, QemuLocator.Program)] = "";
            found = Assert.IsType<QemuSearch.Found>(L([programFiles, scoop], "").Search());
            Assert.Equal(KosmosVersion.Of("10.2.0"), found.Install.Version);

            // Windows's folder names are not case-sensitive: one look each.
            var l = L([@"C:\Program Files\qemu"], @"c:\program files\QEMU\;C:\Windows;C:\Windows");
            Assert.Equal([@"C:\Program Files\qemu", @"C:\Windows"], l.SearchOrder);
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }

    [Fact]
    public void ThisComputersQemuIsSaid()
    {
        // Passes either way; a computer without QEMU is a case the window
        // handles.
        _ = new QemuLocator().Search();
    }
}

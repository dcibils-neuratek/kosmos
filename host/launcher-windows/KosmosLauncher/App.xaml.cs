// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// Where the launcher starts. With no arguments it is the window; with one
// of Cli's words it does that one thing through the same LauncherCore and
// exits.

using System.Windows;

namespace Kosmos.Launcher.Windows;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        if (e.Args.Length > 0 && e.Args[0].StartsWith("--"))
        {
            ShutdownMode = ShutdownMode.OnExplicitShutdown;
            var code = Cli.Run(e.Args);
            Shutdown(code);
            return;
        }
        base.OnStartup(e);
        Theme.Apply(this);
        DispatcherUnhandledException += (_, x) =>
        {
            MessageBox.Show($"Something went wrong: {x.Exception.Message}", Launcher.Name,
                            MessageBoxButton.OK, MessageBoxImage.Warning);
            x.Handled = true;
        };
        var w = new MainWindow();
        MainWindow = w;
        w.Show();
    }
}

using System;
using System.Diagnostics;
using System.IO;

internal static class PackageLauncher
{
    private static int Main(string[] args)
    {
#if UNINSTALL
        const string scriptName = "Uninstall.ps1";
        const string name = "Uninstall";
#else
        const string scriptName = "Install.ps1";
        const string name = "Setup";
#endif
        if (args.Length == 1 && args[0] == "--version")
        {
            Console.WriteLine(name + " 1.0.0");
            return 0;
        }

        string options = "";
#if !UNINSTALL
        if (args.Length == 1 && args[0] == "--disable-daily-restart")
            options = " -DisableDailyRestart";
        else
#endif
        if (args.Length != 0)
        {
            Console.Error.WriteLine("Unsupported arguments. See README.md for installation options.");
            return 87;
        }

        string directory = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(directory, scriptName);
        if (!File.Exists(script))
        {
            Console.Error.WriteLine("Extract the entire release ZIP before running " + name + ".exe.");
            return 2;
        }

        string powershell = Path.Combine(Environment.SystemDirectory,
            @"WindowsPowerShell\v1.0\powershell.exe");
        var start = new ProcessStartInfo(powershell,
            "-NoLogo -NoProfile -NonInteractive -File \"" + script + "\"" + options)
        {
            UseShellExecute = false,
            WorkingDirectory = directory
        };
        try
        {
            using (Process process = Process.Start(start))
            {
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch (System.ComponentModel.Win32Exception error)
        {
            Console.Error.WriteLine(error.Message);
            return error.NativeErrorCode;
        }
    }
}

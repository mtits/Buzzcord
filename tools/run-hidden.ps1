# Runs a program on its own invisible Windows desktop, so the self-test's windows never appear on
# screen or take the keyboard, and waits for it.
#   powershell -ExecutionPolicy Bypass -File tools\run-hidden.ps1 -Exe bin\Buzzcord.exe -Arguments '--selftest bin\selftest.txt --ui bin\ui'
param([Parameter(Mandatory)][string]$Exe, [string]$Arguments = '', [int]$TimeoutSeconds = 540)
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
public static class HiddenDesktop {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SI { public int cb; public string r, desktop, title; public int x, y, w, h, cx, cy, fill, flags; public short show, r2; public IntPtr r3, i, o, e; }
    [StructLayout(LayoutKind.Sequential)] struct PI { public IntPtr process, thread; public int pid, tid; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateDesktopW(string name, IntPtr dev, IntPtr mode, int flags, uint access, IntPtr sa);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr d);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CreateProcessW(string app, StringBuilder cmd, IntPtr a, IntPtr b, bool inherit, int flags, IntPtr env, string dir, ref SI si, out PI pi);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out int code);
    [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr h, int code);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    public static int Run(string exe, string args, int seconds) {
        string name = "BuzzcordTest" + System.Diagnostics.Process.GetCurrentProcess().Id;
        IntPtr d = CreateDesktopW(name, IntPtr.Zero, IntPtr.Zero, 0, 0x10000000, IntPtr.Zero);
        if (d == IntPtr.Zero) throw new Win32Exception();
        try {
            var si = new SI { desktop = "WinSta0\\" + name }; si.cb = Marshal.SizeOf(typeof(SI));
            PI pi;
            if (!CreateProcessW(exe, new StringBuilder("\"" + exe + "\" " + args), IntPtr.Zero, IntPtr.Zero, false, 0, IntPtr.Zero, null, ref si, out pi)) throw new Win32Exception();
            int code = -1;
            if (WaitForSingleObject(pi.process, (uint)seconds * 1000) == 0) GetExitCodeProcess(pi.process, out code);
            else { TerminateProcess(pi.process, -1); code = -2; }
            CloseHandle(pi.process); CloseHandle(pi.thread);
            return code;
        } finally { CloseDesktop(d); }
    }
}
'@
$code = [HiddenDesktop]::Run((Resolve-Path $Exe).Path, $Arguments, $TimeoutSeconds)
Write-Host "exit code $code"
exit $code

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
public static class Mouse {
    public static volatile int Level = -1, State = 1;
    static Dictionary<string, Thread> readers = new Dictionary<string, Thread>();

    [DllImport("cfgmgr32.dll", CharSet=CharSet.Unicode)] static extern int CM_Get_Device_Interface_List_Size(out int len, ref Guid g, string id, int flags);
    [DllImport("cfgmgr32.dll", CharSet=CharSet.Unicode)] static extern int CM_Get_Device_Interface_List(ref Guid g, string id, char[] buf, int len, int flags);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] static extern IntPtr CreateFile(string n, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr t);
    [DllImport("kernel32.dll")] static extern bool ReadFile(IntPtr h, byte[] b, int len, out int read, IntPtr o);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("hid.dll")] static extern bool HidD_GetPreparsedData(IntPtr h, out IntPtr data);
    [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr data, short[] caps);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern int SetWindowRgn(IntPtr h, IntPtr rgn, bool redraw);
    [DllImport("user32.dll")] public static extern int GetWindowRgnBox(IntPtr h, [Out] int[] r);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int l, int t, int r, int b, int w, int h);
    [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string n);
    [DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr p, IntPtr a, string c, string n);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, [Out] int[] r);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int max);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int he, uint flags);

    public static int Scan() {
        Guid g = new Guid("4D1E55B2-F16F-11CF-88CB-001111000030");
        int len;
        CM_Get_Device_Interface_List_Size(out len, ref g, null, 0);
        char[] buf = new char[len];
        CM_Get_Device_Interface_List(ref g, null, buf, len, 0);
        int alive = 0;
        foreach (string path in new string(buf).Split(new char[]{'\0'}, StringSplitOptions.RemoveEmptyEntries)) {
            if (path.ToLower().IndexOf("vid_1d57") < 0) continue;
            if (readers.ContainsKey(path) && readers[path].IsAlive) { alive++; continue; }
            IntPtr h = CreateFile(path, 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (h == new IntPtr(-1)) continue;
            IntPtr data;
            short[] caps = new short[32];
            if (HidD_GetPreparsedData(h, out data)) { HidP_GetCaps(data, caps); HidD_FreePreparsedData(data); }
            if (caps[1] != 0x0A || caps[2] < 5) { CloseHandle(h); continue; }
            IntPtr handle = h;
            int size = caps[2];
            Thread t = new Thread(delegate() {
                byte[] r = new byte[size];
                int n;
                while (ReadFile(handle, r, size, out n, IntPtr.Zero)) {
                    if (n >= 5 && r[0] == 3 && (r[2] == 0x40 || r[2] == 0x41) && r[4] <= 100) {
                        State = r[3];
                        if (r[3] != 0) Level = r[4];
                    }
                }
                CloseHandle(handle);
            });
            t.IsBackground = true;
            t.Start();
            readers[path] = t;
            alive++;
        }
        return alive;
    }
}
'@

[void][Mouse]::SetProcessDPIAware()
$mutex = New-Object System.Threading.Mutex($false, 'MouseBatteryTray')
if (-not $mutex.WaitOne(0)) { exit }

$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.ShowInTaskbar = $false
$form.StartPosition = 'Manual'
$form.TopMost = $true
$g = $form.CreateGraphics()
$k = $g.DpiX / 96
$g.Dispose()
$font = New-Object System.Drawing.Font('Segoe UI', 9)
$tip = New-Object System.Windows.Forms.ToolTip
$script:text = '...'
$script:shift = 0
$posFile = Join-Path $PSScriptRoot 'position.txt'
if (Test-Path $posFile) { $script:shift = [int](Get-Content $posFile) }
$script:drag = $null
$script:bolt = 0

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'MouseBattery.lnk'
$auto = $menu.Items.Add('Запускать вместе с Windows')
$auto.Checked = Test-Path $startup
$auto.add_Click({
    if (Test-Path $startup) { Remove-Item $startup }
    else {
        $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut($startup)
        $lnk.TargetPath = 'powershell.exe'
        $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
        $lnk.WindowStyle = 7
        $lnk.Save()
    }
    $auto.Checked = Test-Path $startup
})
$quit = $menu.Items.Add('Выход')
$quit.add_Click({ if ($round.Checked) { Set-Corners $false }; [System.Windows.Forms.Application]::Exit() })
$roundFile = Join-Path $PSScriptRoot 'rounded.txt'
$round = $menu.Items.Add('Скруглить углы панели задач')
$round.Checked = Test-Path $roundFile
function Set-Corners([bool]$on) {
    $bar = [Mouse]::FindWindow('Shell_TrayWnd', $null)
    if (-not $on) { [void][Mouse]::SetWindowRgn($bar, [IntPtr]::Zero, $true); return }
    $box = New-Object int[] 4
    if ([Mouse]::GetWindowRgnBox($bar, $box) -gt 1 -and $box[0] -eq [int](6 * $k)) { return }
    $r = New-Object int[] 4
    [void][Mouse]::GetWindowRect($bar, $r)
    $m = [int](6 * $k)
    $d = [int](20 * $k)
    $rgn = [Mouse]::CreateRoundRectRgn($m, [int](3 * $k), ($r[2] - $r[0] - $m), ($r[3] - $r[1] - [int](3 * $k)), $d, $d)
    [void][Mouse]::SetWindowRgn($bar, $rgn, $true)
}
$round.add_Click({
    if (Test-Path $roundFile) { Remove-Item $roundFile; Set-Corners $false }
    else { Set-Content $roundFile '1' }
    $round.Checked = Test-Path $roundFile
})
$form.ContextMenuStrip = $menu

$form.add_Paint({
    param($sender, $e)
    $g = $e.Graphics
    $g.TextRenderingHint = 'ClearTypeGridFit'
    $g.SmoothingMode = 'AntiAlias'
    $top = [single](($form.Height - 16 * $k) / 2)
    if ($script:bolt) {
        $g.TranslateTransform([single](3 * $k), $top)
        $g.ScaleTransform([single]$k, [single]$k)
        # Плотная молния со скруглёнными углами в стиле Windows 11
        $pts = [System.Drawing.PointF[]]@(
            (New-Object System.Drawing.PointF 6.6, 1.6), (New-Object System.Drawing.PointF 2.2, 8.8),
            (New-Object System.Drawing.PointF 5.4, 8.8), (New-Object System.Drawing.PointF 4.4, 14.4),
            (New-Object System.Drawing.PointF 9.8, 6.6), (New-Object System.Drawing.PointF 6.2, 6.6))
        $accent = [System.Drawing.ColorTranslator]::FromHtml('#3DDC84')
        $brush = New-Object System.Drawing.SolidBrush $accent
        $pen = New-Object System.Drawing.Pen ($accent, 1.3)
        $pen.LineJoin = 'Round'
        $g.FillPolygon($brush, $pts)
        $g.DrawPolygon($pen, $pts)
        $brush.Dispose(); $pen.Dispose()
        $g.ResetTransform()
    }
    $g.TranslateTransform([single]((5 + $script:bolt) * $k), $top)
    $g.ScaleTransform([single]$k, [single]$k)
    $pen = New-Object System.Drawing.Pen ($form.ForeColor, 1.2)
    $body = New-Object System.Drawing.Drawing2D.GraphicsPath
    $body.AddArc(1, 1, 10, 10, 180, 180)
    $body.AddArc(1, 5, 10, 10, 0, 180)
    $body.CloseFigure()
    $g.DrawPath($pen, $body)
    $g.DrawLine($pen, 6, 4, 6, 7)
    $pen.Dispose(); $body.Dispose()
    $g.ResetTransform()
    $area = New-Object System.Drawing.Rectangle ([int]((20 + $script:bolt) * $k)), 0, ($form.Width - [int]((20 + $script:bolt) * $k)), $form.Height
    [System.Windows.Forms.TextRenderer]::DrawText($g, $script:text, $font, $area, $form.ForeColor, $form.BackColor, [System.Windows.Forms.TextFormatFlags]'VerticalCenter, Left')
})

# Перетаскивание левой кнопкой вдоль панели
$form.add_MouseDown({ param($s, $e) if ($e.Button -eq 'Left') { $script:drag = $e.X } })
$form.add_MouseUp({ $script:drag = $null; Set-Content $posFile $script:shift })
$form.add_MouseMove({
    param($s, $e)
    if ($null -ne $script:drag) {
        $dx = $e.X - $script:drag
        $script:shift += $dx
        $form.Left += $dx
    }
})

function Update-Look {
    if ($round.Checked) { Set-Corners $true }
    $light = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).SystemUsesLightTheme -eq 1
    $form.ForeColor = if ($light) { [System.Drawing.Color]::Black } else { [System.Drawing.Color]::White }

    $bar = [Mouse]::FindWindow('Shell_TrayWnd', $null)
    $notify = [Mouse]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', $null)
    $b = New-Object int[] 4
    $n = New-Object int[] 4
    [void][Mouse]::GetWindowRect($bar, $b)
    [void][Mouse]::GetWindowRect($notify, $n)
    $found = [Mouse]::Scan()
    $charging = $found -and ([Mouse]::State -eq 3 -or [Mouse]::State -eq 2)
    $script:bolt = if ($charging) { 12 } else { 0 }
    $w = [int]((60 + $script:bolt) * $k)
    $h = $b[3] - $b[1] - [int](10 * $k)
    $x = $n[0] - $w + $script:shift

    # В полноэкранных играх и видео прячемся
    $fg = [Mouse]::GetForegroundWindow()
    $cls = New-Object System.Text.StringBuilder 100
    [void][Mouse]::GetClassName($fg, $cls, 100)
    $f = New-Object int[] 4
    [void][Mouse]::GetWindowRect($fg, $f)
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $full = "$cls" -notmatch 'WorkerW|Progman' -and $f[0] -le 0 -and $f[1] -le 0 -and $f[2] -ge $screen.Width -and $f[3] -ge $screen.Height
    $form.Visible = -not $full
    if ($full) { return }

    # Цвет фона берём с панели рядом с элементом
    $px = New-Object System.Drawing.Bitmap 1, 1
    $pg = [System.Drawing.Graphics]::FromImage($px)
    $pg.CopyFromScreen(($x - 2), ($b[1] + [int](6 * $k)), 0, 0, $px.Size)
    $form.BackColor = $px.GetPixel(0, 0)
    $pg.Dispose(); $px.Dispose()

    if ($null -eq $script:drag) {
        [void][Mouse]::SetWindowPos($form.Handle, [IntPtr](-1), $x, ($b[1] + [int](5 * $k)), $w, $h, 0x10)
    }
    $level = if ($found) { [Mouse]::Level } else { -1 }
    $script:text = if ($level -lt 0) { '?' } else { "$level%" }
    $hint = if (-not $found) { 'Приёмник мыши не найден' } elseif ($level -lt 0) { 'Подвигайте мышью' } elseif ([Mouse]::State -eq 3) { 'Заряжается' } elseif ([Mouse]::State -eq 2) { 'Заряжена' } else { 'Заряд мыши' }
    if ($tip.GetToolTip($form) -ne $hint) { $tip.SetToolTip($form, $hint) }
    $form.Invalidate()
}

# Без захвата фокуса и без значка в Alt+Tab
[void][Mouse]::SetWindowLong($form.Handle, -20, 0x08000080)
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 700
$timer.add_Tick({ Update-Look })
$timer.Start()
Update-Look
[System.Windows.Forms.Application]::Run()

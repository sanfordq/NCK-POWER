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

# Тёмное меню со скруглёнными углами
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;
using System.Runtime.InteropServices;
public class DarkRenderer : ToolStripRenderer {
    [StructLayout(LayoutKind.Sequential, Pack = 1)] public struct Blend { public byte Op, Flags, Alpha, Format; }
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("user32.dll")] static extern bool UpdateLayeredWindow(IntPtr h, IntPtr dst, IntPtr pos, ref Size size, IntPtr src, ref Point from, int key, ref Blend blend, int flags);
    // Выводит картинку с попиксельной прозрачностью
    public static void Layer(IntPtr window, Bitmap image) {
        IntPtr screen = GetDC(IntPtr.Zero);
        IntPtr memory = CreateCompatibleDC(screen);
        IntPtr bitmap = image.GetHbitmap(Color.FromArgb(0));
        IntPtr old = SelectObject(memory, bitmap);
        Size size = image.Size;
        Point from = new Point(0, 0);
        Blend blend = new Blend();
        blend.Alpha = 255;
        blend.Format = 1;
        UpdateLayeredWindow(window, screen, IntPtr.Zero, ref size, memory, ref from, 0, ref blend, 2);
        SelectObject(memory, old);
        DeleteObject(bitmap);
        DeleteDC(memory);
        ReleaseDC(IntPtr.Zero, screen);
    }
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);
    public static void Round(IntPtr h) { int v = 2; DwmSetWindowAttribute(h, 33, ref v, 4); }
    protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e) {
        e.Graphics.Clear(Color.FromArgb(16, 16, 18));
    }
    protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e) {
        if (!e.Item.Selected) return;
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(4, 1, e.Item.Width - 8, e.Item.Height - 2);
        using (GraphicsPath p = new GraphicsPath())
        using (SolidBrush b = new SolidBrush(Color.FromArgb(48, 48, 54))) {
            p.AddArc(r.X, r.Y, 10, 10, 180, 90);
            p.AddArc(r.Right - 10, r.Y, 10, 10, 270, 90);
            p.AddArc(r.Right - 10, r.Bottom - 10, 10, 10, 0, 90);
            p.AddArc(r.X, r.Bottom - 10, 10, 10, 90, 90);
            p.CloseFigure();
            g.FillPath(b, p);
        }
    }
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) {
        e.TextColor = Color.White;
        base.OnRenderItemText(e);
    }
    protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e) {
        e.ArrowColor = Color.White;
        base.OnRenderArrow(e);
    }
    protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e) {
        Rectangle r = e.ImageRectangle;
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using (Pen pen = new Pen(Color.FromArgb(61, 220, 132), 2))
            e.Graphics.DrawLines(pen, new Point[] {
                new Point(r.X + r.Width / 5, r.Y + r.Height / 2),
                new Point(r.X + r.Width * 2 / 5, r.Y + r.Height * 7 / 10),
                new Point(r.X + r.Width * 4 / 5, r.Y + r.Height * 3 / 10) });
    }
}
'@

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.Renderer = New-Object DarkRenderer
$menu.BackColor = [System.Drawing.Color]::FromArgb(16, 16, 18)
$menu.ShowImageMargin = $false
$menu.ShowCheckMargin = $true
$menu.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$menu.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 6)
# Закрываем меню при клике мимо него или по Esc
$closer = New-Object System.Windows.Forms.Timer
$closer.Interval = 30
$closer.add_Tick({
    $pressed = $false
    foreach ($key in 1, 2, 4) { if ([DarkRenderer]::GetAsyncKeyState($key) -band 0x8000) { $pressed = $true } }
    $pos = [System.Windows.Forms.Cursor]::Position
    $outside = -not $menu.Bounds.Contains($pos)
    foreach ($d in $script:subs) { if ($d.Visible -and $d.Bounds.Contains($pos)) { $outside = $false } }
    if (($pressed -and $outside) -or ([DarkRenderer]::GetAsyncKeyState(27) -band 0x8000)) { $menu.Close() }
})
$menu.add_Opened({
    [DarkRenderer]::Round($menu.Handle)
    [void][DarkRenderer]::SetForegroundWindow($menu.Handle)
    $closer.Start()
})
$menu.add_Closed({ $closer.Stop() })

# Автозапуск через реестр текущего пользователя
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$command = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
function Test-Auto { $null -ne (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).MouseBattery }
function Enable-Auto {
    Set-ItemProperty $runKey -Name MouseBattery -Value $command
    # Снимаем отключение, сделанное в диспетчере задач
    Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' -Name MouseBattery -ErrorAction SilentlyContinue
}
$oldLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'MouseBattery.lnk'
if (Test-Path $oldLink) { Enable-Auto; Remove-Item $oldLink }
# Если файл переименовали или перенесли, обновляем путь автозапуска
if (Test-Auto) { Set-ItemProperty $runKey -Name MouseBattery -Value $command }

# Возвращаем обычную панель задач тем, кто включал скругление
$roundFile = Join-Path $PSScriptRoot 'rounded.txt'
if (Test-Path $roundFile) {
    [void][Mouse]::SetWindowRgn([Mouse]::FindWindow('Shell_TrayWnd', $null), [IntPtr]::Zero, $true)
    Remove-Item $roundFile
}

$auto = $menu.Items.Add('Запускать вместе с Windows')
$auto.Checked = Test-Auto
$auto.add_Click({
    if (Test-Auto) { Remove-ItemProperty $runKey -Name MouseBattery } else { Enable-Auto }
    $auto.Checked = Test-Auto
})
# Настройки внешнего вида (сохраняются в settings.json)
$cfg = @{ color = 'Как в системе'; icon = 'Контур мыши'; size = 'Обычный'; show = 'Значок и проценты'; bolt = 'Зелёная'; low = 'Да'; side = 'Справа'; notify = 'Да' }
$cfgFile = Join-Path $PSScriptRoot 'settings.json'
if (Test-Path $cfgFile) {
    $saved = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($key in @($cfg.Keys)) { if ($saved.$key) { $cfg[$key] = $saved.$key } }
}
$colors = [ordered]@{ 'Как в системе' = ''; 'Белый' = '#FFFFFF'; 'Зелёный' = '#3DDC84'; 'Голубой' = '#29C5F6'
    'Синий' = '#5B8CFF'; 'Фиолетовый' = '#B28DFF'; 'Розовый' = '#FF7AC6'; 'Жёлтый' = '#FFC233'; 'Оранжевый' = '#FF8A3D'; 'Красный' = '#FF5A52' }
$bolts = [ordered]@{ 'Зелёная' = '#3DDC84'; 'Жёлтая' = '#FFC233'; 'Голубая' = '#29C5F6'; 'Белая' = '#FFFFFF' }
$sizes = [ordered]@{ 'Маленький' = 0.85; 'Обычный' = 1.0; 'Крупный' = 1.2 }
$script:subs = @()

function Add-Choice($parent, $title, $key, $options) {
    $sub = New-Object System.Windows.Forms.ToolStripMenuItem $title
    $drop = $sub.DropDown
    $drop.Renderer = $menu.Renderer
    $drop.BackColor = $menu.BackColor
    $drop.ShowImageMargin = $false
    $drop.ShowCheckMargin = $true
    $drop.add_Opened({ param($d) [DarkRenderer]::Round($d.Handle) })
    foreach ($option in $options) {
        $item = $sub.DropDownItems.Add($option)
        $item.Tag = $key
        $item.Checked = $cfg[$key] -eq $option
        $item.add_Click({
            param($sender)
            $cfg[$sender.Tag] = $sender.Text
            foreach ($other in $sender.Owner.Items) { $other.Checked = $other -eq $sender }
            $cfg | ConvertTo-Json | Set-Content $cfgFile -Encoding UTF8
            Update-Look
        })
    }
    $script:subs += $drop
    [void]$parent.Items.Add($sub)
}

# Все настройки вида в одном разделе
$view = New-Object System.Windows.Forms.ToolStripMenuItem 'Внешний вид'
$viewDrop = $view.DropDown
$viewDrop.Renderer = $menu.Renderer
$viewDrop.BackColor = $menu.BackColor
$viewDrop.ShowImageMargin = $false
$viewDrop.add_Opened({ param($d) [DarkRenderer]::Round($d.Handle) })
$script:subs += $viewDrop
[void]$menu.Items.Add($view)

Add-Choice $viewDrop 'Цвет' 'color' $colors.Keys
Add-Choice $viewDrop 'Значок' 'icon' @('Контур мыши', 'Мышь с заливкой', 'Батарейка')
Add-Choice $viewDrop 'Размер' 'size' $sizes.Keys
Add-Choice $viewDrop 'Показывать' 'show' @('Значок и проценты', 'Только проценты', 'Только значок')
Add-Choice $viewDrop 'Проценты' 'side' @('Справа', 'Слева')
Add-Choice $viewDrop 'Цвет молнии' 'bolt' $bolts.Keys
Add-Choice $viewDrop 'Красный при 20% и ниже' 'low' @('Да', 'Нет')

function Get-Hex($hex) { [System.Drawing.ColorTranslator]::FromHtml($hex) }

function Show-Layer {
    $bmp = New-Object System.Drawing.Bitmap $script:w, $script:h
    $bmp.SetResolution((96 * $k), (96 * $k))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    # почти невидимый фон, чтобы клики попадали в значок
    $g.Clear([System.Drawing.Color]::FromArgb(1, 128, 128, 128))
    $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.SmoothingMode = 'AntiAlias'
    $z = [single]($k * $sizes[$cfg.size])
    $top = [single](($script:h - 16 * $z) / 2)
    $level = [Mouse]::Level
    $ink = if ($script:sleep) { [System.Drawing.Color]::Gray }
           elseif ($cfg.low -eq 'Да' -and $level -ge 0 -and $level -le 20) { Get-Hex '#FF5A52' }
           elseif ($colors[$cfg.color]) { Get-Hex $colors[$cfg.color] }
           else { $form.ForeColor }
    $pen = New-Object System.Drawing.Pen ($ink, 1.2)
    $brush = New-Object System.Drawing.SolidBrush $ink
    $x = 3
    $g.TranslateTransform(0, $top)
    $g.ScaleTransform($z, $z)

    if ($script:sleep) {
        $g.DrawLines($pen, [System.Drawing.Point[]]@(
            (New-Object System.Drawing.Point 4, 3), (New-Object System.Drawing.Point 10, 3),
            (New-Object System.Drawing.Point 4, 10), (New-Object System.Drawing.Point 10, 10)))
        $x += 12
    } elseif ($script:bolt) {
        $pts = [System.Drawing.PointF[]]@(
            (New-Object System.Drawing.PointF 9.6, 1.6), (New-Object System.Drawing.PointF 5.2, 8.8),
            (New-Object System.Drawing.PointF 8.4, 8.8), (New-Object System.Drawing.PointF 7.4, 14.4),
            (New-Object System.Drawing.PointF 12.8, 6.6), (New-Object System.Drawing.PointF 9.2, 6.6))
        $color = Get-Hex $bolts[$cfg.bolt]
        $bb = New-Object System.Drawing.SolidBrush $color
        $bp = New-Object System.Drawing.Pen ($color, 1.3)
        $bp.LineJoin = 'Round'
        $g.FillPolygon($bb, $pts)
        $g.DrawPolygon($bp, $pts)
        $bb.Dispose(); $bp.Dispose()
        $x += 12
    }

    $left = $cfg.side -eq 'Слева' -and $cfg.show -eq 'Значок и проценты'
    $textX = $x
    if ($left) { $x += 40 }

    if ($cfg.show -ne 'Только проценты') {
        $fill = [single](([Math]::Max($level, 0)) / 100)
        $body = New-Object System.Drawing.Drawing2D.GraphicsPath
        if ($cfg.icon -eq 'Батарейка') {
            $body.AddRectangle((New-Object System.Drawing.Rectangle ($x + 2), 3, 8, 12))
            $g.FillRectangle($brush, ($x + 4), 1, 4, 2)
            $g.FillRectangle($brush, [single]($x + 3.5), [single](13.5 - 9 * $fill), [single]5, [single](9 * $fill))
        } else {
            $body.AddArc(($x + 1), 1, 10, 10, 180, 180)
            $body.AddArc(($x + 1), 5, 10, 10, 0, 180)
            $body.CloseFigure()
            if ($cfg.icon -eq 'Мышь с заливкой') {
                $g.SetClip((New-Object System.Drawing.RectangleF $x, ([single](15 - 14 * $fill)), 14, ([single](14 * $fill))))
                $g.FillPath($brush, $body)
                $g.ResetClip()
            } else {
                $g.DrawLine($pen, ($x + 6), 4, ($x + 6), 7)
            }
        }
        $g.DrawPath($pen, $body)
        $body.Dispose()
        $x += 15
    }
    $g.ResetTransform()
    $pen.Dispose(); $brush.Dispose()

    if ($cfg.show -ne 'Только значок') {
        $f = New-Object System.Drawing.Font('Segoe UI', [single](9 * $sizes[$cfg.size]))
        $format = New-Object System.Drawing.StringFormat
        $format.LineAlignment = 'Center'
        $format.FormatFlags = 'NoWrap'
        $area = New-Object System.Drawing.RectangleF ([single]($x * $z)), 0, ([single]($script:w - $x * $z)), ([single]$script:h)
        if ($left) {
            $format.Alignment = 'Far'
            $area = New-Object System.Drawing.RectangleF ([single]($textX * $z)), 0, ([single](40 * $z)), ([single]$script:h)
        }
        $textBrush = New-Object System.Drawing.SolidBrush $ink
        $g.DrawString($script:text, $f, $textBrush, $area, $format)
        $textBrush.Dispose(); $format.Dispose(); $f.Dispose()
    }
    $g.Dispose()
    [DarkRenderer]::Layer($form.Handle, $bmp)
    $bmp.Dispose()
}

Add-Choice $menu 'Уведомления' 'notify' @('Да', 'Нет')

# Уведомления Windows: каждое приходит один раз
$balloon = New-Object System.Windows.Forms.NotifyIcon
$balloon.Icon = [System.Drawing.SystemIcons]::Information
$hide = New-Object System.Windows.Forms.Timer
$hide.Interval = 10000
$hide.add_Tick({ $balloon.Visible = $false; $hide.Stop() })
$script:lowSent = $false
$script:fullSent = $false
function Show-Note($message) {
    if ($cfg.notify -ne 'Да') { return }
    $balloon.Visible = $true
    $balloon.ShowBalloonTip(8000, 'NCK-POWER', $message, 'Info')
    $hide.Stop(); $hide.Start()
}
function Test-Notes {
    $level = [Mouse]::Level
    $state = [Mouse]::State
    if ($level -lt 0 -or $state -eq 0) { return }  # нет данных или мышь спит
    if ($state -eq 1) {
        $script:fullSent = $false
        if ($level -le 20 -and -not $script:lowSent) {
            Show-Note "Низкий заряд мыши: $level%. Поставьте на зарядку."
            $script:lowSent = $true
        }
    } else {
        $script:lowSent = $false
        if ($state -eq 2 -and -not $script:fullSent) {
            Show-Note 'Мышь полностью заряжена. Можно снять с зарядки.'
            $script:fullSent = $true
        }
    }
}
# Сброс: обычный вид и место значка (автозапуск не меняется)
$defaults = $cfg.Clone()
$defaults.color = 'Как в системе'; $defaults.icon = 'Контур мыши'; $defaults.size = 'Обычный'
$defaults.show = 'Значок и проценты'; $defaults.bolt = 'Зелёная'; $defaults.low = 'Да'
$defaults.side = 'Справа'; $defaults.notify = 'Да'
$reset = $menu.Items.Add('Сбросить настройки')
$reset.add_Click({
    foreach ($key in @($defaults.Keys)) { $cfg[$key] = $defaults[$key] }
    Remove-Item $cfgFile, $posFile -ErrorAction SilentlyContinue
    $script:shift = 0
    foreach ($drop in $script:subs) {
        foreach ($item in $drop.Items) { if ($item.Tag) { $item.Checked = $cfg[$item.Tag] -eq $item.Text } }
    }
    Update-Look
})
# Впишите свой ник GitHub вместо YOUR_NAME
$version = '1.0'
$repo = 'sanfordq/NCK-POWER'

$update = $menu.Items.Add('Проверить обновления')
$update.add_Click({
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        # Страница последнего релиза сама перенаправляет на его тег (без лимита API)
        $request = [Net.WebRequest]::Create("https://github.com/$repo/releases/latest")
        $request.Timeout = 10000
        $response = $request.GetResponse()
        $address = $response.ResponseUri.AbsoluteUri
        $response.Close()
        if ($address -notmatch '/releases/tag/[vV]?([0-9][0-9.]*)$') { throw 'Релиз не найден' }
        $latest = [version]$Matches[1]
        if ($latest -gt [version]$version) {
            $answer = [System.Windows.Forms.MessageBox]::Show("Есть новая версия $latest. Открыть страницу загрузки?", 'NCK-POWER', 'YesNo', 'Information')
            if ($answer -eq 'Yes') { Start-Process "https://github.com/$repo/releases/latest" }
        } else {
            [void][System.Windows.Forms.MessageBox]::Show("У вас последняя версия ($version).", 'NCK-POWER')
        }
    } catch {
        [void][System.Windows.Forms.MessageBox]::Show('Не удалось проверить обновления. Проверьте интернет и наличие релиза на GitHub.', 'NCK-POWER')
    }
})

$about = $menu.Items.Add('О программе')
$about.add_Click({
    $text = "NCK-POWER $version`nЗаряд мыши на панели задач Windows.`nСделано вместе с Claude.`n`nОткрыть страницу на GitHub?"
    $answer = [System.Windows.Forms.MessageBox]::Show($text, 'О программе', 'YesNo', 'Information')
    if ($answer -eq 'Yes') { Start-Process "https://github.com/$repo" }
})
$quit = $menu.Items.Add('Выход')
$quit.add_Click({ [System.Windows.Forms.Application]::Exit() })
$form.ContextMenuStrip = $menu
$script:sleep = $false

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
    $light = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).SystemUsesLightTheme -eq 1
    $form.ForeColor = if ($light) { [System.Drawing.Color]::Black } else { [System.Drawing.Color]::White }

    $bar = [Mouse]::FindWindow('Shell_TrayWnd', $null)
    $notify = [Mouse]::FindWindowEx($bar, [IntPtr]::Zero, 'TrayNotifyWnd', $null)
    $b = New-Object int[] 4
    $n = New-Object int[] 4
    [void][Mouse]::GetWindowRect($bar, $b)
    [void][Mouse]::GetWindowRect($notify, $n)
    if ($bar -eq [IntPtr]::Zero -or $n[0] -le 0) { return }  # панель ещё не загрузилась
    $found = [Mouse]::Scan()
    $charging = $found -and ([Mouse]::State -eq 3 -or [Mouse]::State -eq 2)
    $script:bolt = if ($charging) { 12 } else { 0 }
    if ($found) { Test-Notes }
    $script:sleep = $found -and [Mouse]::State -eq 0 -and [Mouse]::Level -ge 0
    $units = 6
    if ($script:bolt -or $script:sleep) { $units += 12 }
    if ($cfg.show -ne 'Только проценты') { $units += 15 }
    if ($cfg.show -ne 'Только значок') { $units += 40 }
    $w = [int]($units * $k * $sizes[$cfg.size])
    $h = $b[3] - $b[1] - 2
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

    $script:w = $w
    $script:h = $h

    if ($null -eq $script:drag) {
        [void][Mouse]::SetWindowPos($form.Handle, [IntPtr](-1), $x, ($b[1] + 2), $w, $h, 0x10)
    }
    $level = if ($found) { [Mouse]::Level } else { -1 }
    $script:text = if ($level -lt 0) { '?' } else { "$level%" }
    $hint = if (-not $found) { 'Приёмник мыши не найден' } elseif ($level -lt 0) { 'Подвигайте мышью' } elseif ([Mouse]::State -eq 3) { 'Заряжается' } elseif ([Mouse]::State -eq 2) { 'Заряжена' } elseif ($script:sleep) { 'Мышь спит' } else { 'Заряд мыши' }
    if ($tip.GetToolTip($form) -ne $hint) { $tip.SetToolTip($form, $hint) }
    Show-Layer
}

# Ошибки пишем в error.log рядом со скриптом
trap { Add-Content (Join-Path $PSScriptRoot 'error.log') "$(Get-Date) $_"; continue }

# Без захвата фокуса и без значка в Alt+Tab
[void][Mouse]::SetWindowLong($form.Handle, -20, 0x08080080)
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 700
$timer.add_Tick({ Update-Look })
$timer.Start()
Update-Look
[System.Windows.Forms.Application]::Run()

// Automation-only drag source for the G4 harness (issue #32).
// Creates a small visible WinForms source window, starts an OLE drag with
// CF_HDROP (DataFormats.FileDrop) from its MouseDown handler and injects real
// mouse movement/button through SendInput so Windows' OLE/Shell drag loop
// hits the target window and posts WM_DROPFILES to it. Not part of the
// product or of the C layer.
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

static class Program {
    [DllImport("user32.dll")]
    static extern int GetSystemMetrics(int nIndex);
    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hWnd);

    [StructLayout(LayoutKind.Sequential)]
    struct MOUSEINPUT {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct INPUT {
        public uint type;
        public MOUSEINPUT mi;
    }
    [DllImport("user32.dll", SetLastError = true)]
    static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    const uint INPUT_MOUSE = 0;
    const uint MOUSEEVENTF_MOVE = 0x0001;
    const uint MOUSEEVENTF_ABSOLUTE = 0x8000;
    const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    const uint MOUSEEVENTF_LEFTUP = 0x0004;

    static void MouseMoveAbs(int x, int y) {
        int sw = GetSystemMetrics(0);
        int sh = GetSystemMetrics(1);
        int nx = (int)Math.Round((double)x * 65535.0 / Math.Max(1, sw - 1));
        int ny = (int)Math.Round((double)y * 65535.0 / Math.Max(1, sh - 1));
        INPUT[] inp = new INPUT[1];
        inp[0].type = INPUT_MOUSE;
        inp[0].mi.dx = nx;
        inp[0].mi.dy = ny;
        inp[0].mi.mouseData = 0;
        inp[0].mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE;
        inp[0].mi.time = 0;
        inp[0].mi.dwExtraInfo = IntPtr.Zero;
        SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
    }

    static void MouseButton(uint flag) {
        INPUT[] inp = new INPUT[1];
        inp[0].type = INPUT_MOUSE;
        inp[0].mi.dx = 0;
        inp[0].mi.dy = 0;
        inp[0].mi.mouseData = 0;
        inp[0].mi.dwFlags = flag;
        inp[0].mi.time = 0;
        inp[0].mi.dwExtraInfo = IntPtr.Zero;
        SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
    }

    [STAThread]
    static int Main(string[] args) {
        if (args.Length < 5) {
            Console.Error.WriteLine("uso: drag_source.exe srcX srcY dstX dstY file [file...]");
            return 2;
        }
        int srcX = int.Parse(args[0]);
        int srcY = int.Parse(args[1]);
        int dstX = int.Parse(args[2]);
        int dstY = int.Parse(args[3]);
        string[] files = new string[args.Length - 4];
        Array.Copy(args, 4, files, 0, files.Length);
        string result = "NOT_RUN";
        Exception err = null;
        Thread t = new Thread(delegate() {
            Form form = null;
            ManualResetEvent dragDone = new ManualResetEvent(false);
            try {
                form = new Form();
                form.Text = "G4 Drag Source";
                form.FormBorderStyle = FormBorderStyle.None;
                form.StartPosition = FormStartPosition.Manual;
                form.Location = new Point(srcX - 60, srcY - 25);
                form.Size = new Size(120, 50);
                form.ShowInTaskbar = false;
                form.Show();
                Application.DoEvents();
                // No WinForms .NET Framework, TopMost antes de Show nao vira WS_EX_TOPMOST.
                form.TopMost = true;
                form.Activate();
                SetForegroundWindow(form.Handle);
                Application.DoEvents();
                DataObject data = new DataObject();
                data.SetData(DataFormats.FileDrop, files);
                form.MouseDown += delegate(object s, MouseEventArgs e) {
                    if (e.Button == MouseButtons.Left) {
                        try {
                            DragDropEffects eff = form.DoDragDrop(data, DragDropEffects.Copy);
                            result = eff.ToString();
                        } catch (Exception ex) {
                            err = ex;
                        } finally {
                            dragDone.Set();
                        }
                    }
                };
                MouseMoveAbs(srcX, srcY);
                Application.DoEvents();
                Thread.Sleep(180);
                Application.DoEvents();
                Thread mover = new Thread(delegate() {
                    Thread.Sleep(350);
                    for (int k = 1; k <= 12; k++) {
                        int x = srcX + (dstX - srcX) * k / 12;
                        int y = srcY + (dstY - srcY) * k / 12;
                        MouseMoveAbs(x, y);
                        Thread.Sleep(35);
                    }
                    MouseMoveAbs(dstX, dstY);
                    Thread.Sleep(600);
                    MouseMoveAbs(dstX + 1, dstY);
                    Thread.Sleep(80);
                    MouseMoveAbs(dstX, dstY);
                    Thread.Sleep(120);
                    MouseButton(MOUSEEVENTF_LEFTUP);
                });
                mover.IsBackground = true;
                mover.Start();
                MouseButton(MOUSEEVENTF_LEFTDOWN);
                DateTime deadline = DateTime.UtcNow.AddSeconds(10);
                while (!dragDone.WaitOne(10)) {
                    Application.DoEvents();
                    if (DateTime.UtcNow > deadline) break;
                }
                if (!dragDone.WaitOne(0)) err = new Exception("timeout esperando o drop");
                mover.Join(1000);
                if (form != null && !form.IsDisposed) {
                    form.Close();
                    form.Dispose();
                    form = null;
                }
            } catch (Exception e) {
                if (err == null) err = e;
            }
        });
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
        if (!t.Join(15000)) { Console.WriteLine("TIMEOUT"); return 3; }
        if (err != null) { Console.WriteLine("ERR:" + err.ToString()); return 4; }
        Console.WriteLine("effect=" + result);
        return 0;
    }
}

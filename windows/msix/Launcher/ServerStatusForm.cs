using System.Diagnostics;
using System.Net.Http;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace OrderRestro.Launcher;

/// <summary>
/// Shows server mode, component health (PostgreSQL, Backend, Web), LAN URLs
/// for other restaurant devices, and Start / Stop / Restart controls.
/// </summary>
internal sealed class ServerStatusForm : Form
{
    private readonly AppConfig _config;
    private readonly ServerSupervisor? _supervisor;
    private readonly Func<Task> _startServerAsync;
    private readonly Func<Task> _stopServerAsync;
    private readonly Action _reloadWeb;
    private readonly Action _switchMode;

    private readonly Label _pgStatus = new() { AutoSize = true };
    private readonly Label _beStatus = new() { AutoSize = true };
    private readonly Label _webStatus = new() { AutoSize = true };
    private readonly Button _startBtn = new() { Text = "Start Server", Size = new Size(105, 30) };
    private readonly Button _stopBtn = new() { Text = "Stop Server", Size = new Size(105, 30) };
    private readonly Button _restartBtn = new() { Text = "Restart", Size = new Size(90, 30) };
    private readonly Button _refreshBtn = new() { Text = "Refresh", Size = new Size(85, 30) };
    private readonly Label _actionStatus = new() { AutoSize = false, Size = new Size(520, 22), ForeColor = Color.DimGray };

    public ServerStatusForm(
        AppConfig config,
        ServerSupervisor? supervisor,
        Func<Task> startServerAsync,
        Func<Task> stopServerAsync,
        Action reloadWeb,
        Action switchMode)
    {
        _config = config;
        _supervisor = supervisor;
        _startServerAsync = startServerAsync;
        _stopServerAsync = stopServerAsync;
        _reloadWeb = reloadWeb;
        _switchMode = switchMode;

        Text = "OrderRestro Server & Network Status";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        StartPosition = FormStartPosition.CenterParent;
        MaximizeBox = false;
        MinimizeBox = false;
        Font = new Font("Segoe UI", 9.5f);
        ClientSize = new Size(560, config.IsEmbedded ? 470 : 220);

        var y = 16;

        var modeGroup = new GroupBox
        {
            Text = "Mode",
            Location = new Point(16, y),
            Size = new Size(528, 76),
        };
        var modeLabel = new Label
        {
            Text = config.IsEmbedded
                ? $"Embedded Server (This PC) — {config.ServerUrl}"
                : $"Connected to Existing Server — {config.ServerUrl}",
            Location = new Point(14, 24),
            Size = new Size(370, 22),
            Font = new Font("Segoe UI", 9.5f, FontStyle.Bold),
        };
        var switchBtn = new Button
        {
            Text = config.IsEmbedded ? "Switch to Client…" : "Switch Mode…",
            Location = new Point(394, 20),
            Size = new Size(120, 28),
        };
        switchBtn.Click += (_, _) =>
        {
            Close();
            _switchMode();
        };
        modeGroup.Controls.Add(modeLabel);
        modeGroup.Controls.Add(switchBtn);
        Controls.Add(modeGroup);
        y += 88;

        if (config.IsEmbedded)
        {
            var statusGroup = new GroupBox
            {
                Text = "Embedded Server Components",
                Location = new Point(16, y),
                Size = new Size(528, 128),
            };
            _pgStatus.Location = new Point(16, 26);
            _beStatus.Location = new Point(196, 26);
            _webStatus.Location = new Point(366, 26);

            _startBtn.Location = new Point(16, 62);
            _stopBtn.Location = new Point(128, 62);
            _restartBtn.Location = new Point(240, 62);
            _refreshBtn.Location = new Point(338, 62);

            var logsBtn = new Button { Text = "Open Logs", Location = new Point(430, 62), Size = new Size(84, 30) };
            logsBtn.Click += (_, _) =>
            {
                Directory.CreateDirectory(ServerPaths.ServerLogDir);
                Process.Start(new ProcessStartInfo(ServerPaths.ServerLogDir) { UseShellExecute = true });
            };

            _startBtn.Click += async (_, _) => await RunControlAsync("Starting server…", async () =>
            {
                await _startServerAsync();
                _reloadWeb();
            });
            _stopBtn.Click += async (_, _) => await RunControlAsync("Stopping server…", _stopServerAsync);
            _restartBtn.Click += async (_, _) => await RunControlAsync("Restarting server…", async () =>
            {
                await _stopServerAsync();
                await _startServerAsync();
                _reloadWeb();
            });
            _refreshBtn.Click += async (_, _) => await RefreshHealthAsync();

            _actionStatus.Location = new Point(16, 98);
            statusGroup.Controls.AddRange(new Control[]
            {
                _pgStatus, _beStatus, _webStatus,
                _startBtn, _stopBtn, _restartBtn, _refreshBtn, logsBtn,
                _actionStatus
            });
            Controls.Add(statusGroup);
            y += 140;

            var lanGroup = new GroupBox
            {
                Text = "Restaurant Network Mode (LAN Access)",
                Location = new Point(16, y),
                Size = new Size(528, 174),
            };
            var lanHelp = new Label
            {
                Text = "Other PCs, Macs, tablets, and phones on the same Wi-Fi can open:",
                Location = new Point(14, 22),
                Size = new Size(500, 20),
                ForeColor = SystemColors.GrayText,
            };
            var ips = GetLocalLanIps();
            var primaryUrl = ips.Count > 0
                ? $"http://{ips[0]}:{ServerPaths.WebPort}"
                : $"http://localhost:{ServerPaths.WebPort}";

            var lanBox = new TextBox
            {
                Text = ips.Count > 0
                    ? string.Join(Environment.NewLine, ips.Select(ip => $"http://{ip}:{ServerPaths.WebPort}"))
                    : "No active LAN IPv4 address detected.",
                Location = new Point(14, 46),
                Size = new Size(396, 54),
                Multiline = true,
                ReadOnly = true,
                Font = new Font("Consolas", 9.5f),
            };
            var copyBtn = new Button
            {
                Text = "Copy URL",
                Location = new Point(418, 46),
                Size = new Size(94, 30),
                Enabled = ips.Count > 0,
            };
            copyBtn.Click += (_, _) =>
            {
                Clipboard.SetText(primaryUrl);
                _actionStatus.Text = $"Copied {primaryUrl}";
            };
            var fwNote = new Label
            {
                Text = "PostgreSQL stays bound to 127.0.0.1 only. If LAN devices cannot connect, allow OrderRestro (port 1995) in Windows Defender Firewall.",
                Location = new Point(14, 108),
                Size = new Size(500, 44),
                ForeColor = SystemColors.GrayText,
                Font = new Font("Segoe UI", 8.5f),
            };
            lanGroup.Controls.AddRange(new Control[] { lanHelp, lanBox, copyBtn, fwNote });
            Controls.Add(lanGroup);
            y += 186;
        }

        var closeBtn = new Button
        {
            Text = "Close",
            Location = new Point(454, y + 6),
            Size = new Size(90, 30),
            DialogResult = DialogResult.Cancel,
        };
        Controls.Add(closeBtn);
        CancelButton = closeBtn;

        if (config.IsEmbedded)
        {
            Shown += async (_, _) => await RefreshHealthAsync();
        }
    }

    private async Task RunControlAsync(string busyText, Func<Task> action)
    {
        SetBusy(true, busyText);
        try
        {
            await action();
            _actionStatus.Text = "Done.";
        }
        catch (Exception ex)
        {
            _actionStatus.Text = ex.Message;
        }
        finally
        {
            SetBusy(false, _actionStatus.Text);
            await RefreshHealthAsync();
        }
    }

    private void SetBusy(bool busy, string message)
    {
        _startBtn.Enabled = !busy;
        _stopBtn.Enabled = !busy;
        _restartBtn.Enabled = !busy;
        _refreshBtn.Enabled = !busy;
        _actionStatus.Text = message;
    }

    private async Task RefreshHealthAsync()
    {
        if (!_config.IsEmbedded) return;
        var beOk = (await AppConfig.TestConnectionAsync($"http://127.0.0.1:{ServerPaths.BackendPort}", CancellationToken.None)).Ok;
        var webOk = (await AppConfig.TestConnectionAsync($"http://127.0.0.1:{ServerPaths.WebPort}", CancellationToken.None)).Ok;
        var pgOk = beOk || (_supervisor is not null && await IsPortOpenAsync("127.0.0.1", ServerPaths.PostgresPort));

        _pgStatus.Text = pgOk ? "● PostgreSQL: Running" : "○ PostgreSQL: Stopped";
        _pgStatus.ForeColor = pgOk ? Color.SeaGreen : Color.Gray;

        _beStatus.Text = beOk ? "● Backend: Running" : "○ Backend: Stopped";
        _beStatus.ForeColor = beOk ? Color.SeaGreen : Color.Gray;

        _webStatus.Text = webOk ? "● Web App: Running" : "○ Web App: Stopped";
        _webStatus.ForeColor = webOk ? Color.SeaGreen : Color.Gray;
    }

    private static async Task<bool> IsPortOpenAsync(string host, int port)
    {
        try
        {
            using var client = new TcpClient();
            using var cts = new CancellationTokenSource(500);
            await client.ConnectAsync(host, port, cts.Token);
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static List<string> GetLocalLanIps()
    {
        var result = new List<string>();
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.OperationalStatus != OperationalStatus.Up) continue;
            if (ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel) continue;
            foreach (var ua in ni.GetIPProperties().UnicastAddresses)
            {
                if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                var ip = ua.Address.ToString();
                if (!ip.StartsWith("169.254.", StringComparison.Ordinal) && !result.Contains(ip))
                {
                    result.Add(ip);
                }
            }
        }
        return result;
    }
}
